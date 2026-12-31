"""Local, fixed-vowel CPU inference for the verified DaFeiYu speech-v1 checkpoint."""
import collections, hashlib, io, math, os, pickle, zipfile
from pathlib import Path
import numpy as np

ROOT=Path(__file__).resolve().parent.parent
RVC=Path(os.environ.get("WHALERVC",ROOT/"VoiceRuntime"/"voice"/"release"))
PTH=RVC/"dafeiyu-speech-rvc-v1.pth"
INDEX=RVC/"dafeiyu-speech-rvc-v1.index"
BASE_SHA="6f4576495afb30b4cdf8d57e58eea983aa480fa86ce6a84ad4e5f1bed682bfec"
INDEX_SHA="0cf0c11013db1ab7f061e1ec11df78f57397e34ae49ae52eff44c244f5efd86a"

def check(path, sha):
    with path.open('rb') as fp:
        if hashlib.file_digest(fp,'sha256').hexdigest()!=sha:
            raise ValueError('Unexpected model file: '+str(path))

def load():
    check(PTH, BASE_SHA)
    with zipfile.ZipFile(PTH) as archive:
        name = archive.namelist()[0]
        class Reader(pickle.Unpickler):
            def find_class(self,mod,item):
                return {('collections','OrderedDict'):collections.OrderedDict,
                        ('torch','HalfStorage'):np.float16,
                        ('torch._utils','_rebuild_tensor_v2'):self.tensor}[mod,item]
            def persistent_load(self,key):
                kind,dtype,n,device,count=key
                assert kind=='storage' and dtype==np.float16
                return np.frombuffer(archive.read(name[:-4]+'/'+n),dtype=dtype,count=count)
            @staticmethod
            def tensor(storage,start,shape,stride,*args):
                assert np.prod(shape)==len(storage) and start==0
                x=storage.reshape(shape)
                assert all(a==b*2 or s==1 for a,b,s in zip(x.strides,stride,shape))
                return x.astype('f')
        return Reader(io.BytesIO(archive.read(name))).load()

def leaky(x,slope=.1):
    return np.maximum(x,slope*x)

def windows(x,k,dilation=1,stride=1):
    span=(k-1)*dilation+1
    pad=(span-stride)//2
    if pad: x=np.pad(x,((pad,pad),(0,0)))
    return np.lib.stride_tricks.sliding_window_view(x,span,axis=0)[::stride,:,::dilation]

class FixedVowel:
    """One voiced vowel per forward pass. No microphone, note tracking or song input."""
    def __init__(self):
        self.w=load()['weight']
        for name in list(self.w):
            if name.endswith('.weight_v'):
                key=name[:-2]
                v=self.w.pop(name)
                self.w[key]=v*(self.w.pop(key+'_g')/np.linalg.norm(v,axis=(1,2),keepdims=True))
        self.speaker=self.w['emb_g.weight'][:1]
        self.head=self.w['dec.conv_post.weight'].reshape(-1)

    def conv(self,name,x,d=1,s=1):
        w=self.w[name+'.weight']
        if w.ndim==3 and w.shape[2]>1:
            # Materialize time-major windows, use Accelerate SGEMM for the dot products.
            patches=windows(x,w.shape[2],d,s)
            x=np.ascontiguousarray(patches.transpose(0,2,1)).reshape(len(patches),-1)
            w=np.ascontiguousarray(w.transpose(0,2,1))
        return x@w.reshape(len(w),-1).T+self.w[name+'.bias']

    def norm(self,name,x):
        z=(x-x.mean(1,keepdims=True))/np.sqrt(x.var(1,keepdims=True)+1e-5)
        return z*self.w[name+'.gamma']+self.w[name+'.beta']

    def encode(self,phone,hz):
        from scipy.special import softmax
        pitch=round(1+254*math.log((700+hz)/750)/math.log(1800/750))
        x=leaky((self.conv('enc_p.emb_phone',phone)+self.w['enc_p.emb_pitch.weight'][pitch])*math.sqrt(192))
        T=len(x)
        offset=np.arange(T)[None,:]-np.arange(T)[:,None]
        lookup=np.where(abs(offset)<=10,offset+10,21)
        for layer in range(6):
            a='enc_p.encoder.attn_layers.%d.'%layer
            q,k,v=[self.conv(a+'conv_'+i,x).reshape(T,2,96).transpose(1,0,2) for i in 'qkv']
            def relative(what):
                return np.pad(self.w[a+'emb_rel_'+what][0],((0,1),(0,0)))[lookup]
            logits=q@k.transpose(0,2,1)+np.einsum('htc,tsc->hts',q,relative('k'))
            att=softmax(logits/math.sqrt(96),axis=-1)
            y=att@v+np.einsum('hts,tsc->htc',att,relative('v'))
            x=self.norm('enc_p.encoder.norm_layers_1.%d'%layer,
                        x+self.conv(a+'conv_o',y.transpose(1,0,2).reshape(T,192)))
            f='enc_p.encoder.ffn_layers.%d.'%layer
            y=self.conv(f+'conv_2',np.maximum(0,self.conv(f+'conv_1',x)))
            x=self.norm('enc_p.encoder.norm_layers_2.%d'%layer,x+y)
        return np.split(self.conv('enc_p.proj',x),2,axis=1)

    def reverse_flow(self,z):
        from scipy.special import expit
        for i in [6,4,2,0]:
            p='flow.flows.%d.'%i
            left,right=np.split(z[:,::-1],2,axis=1)
            x=self.conv(p+'pre',left)
            cond=self.conv(p+'enc.cond_layer',self.speaker).reshape(3,384)
            out=0
            for j in range(3):
                a,b=np.split(self.conv(p+'enc.in_layers.%d'%j,x)+cond[j],2,axis=1)
                y=self.conv(p+'enc.res_skip_layers.%d'%j,np.tanh(a)*expit(b))
                if j<2: x+=y[:,:192]
                out=out+y[:,-192:]
            z=np.concatenate((left,right-self.conv(p+'post',out)),axis=1)
        return z

    def up(self,x,i,stride):
        name='dec.ups.%d'%i
        w=self.w[name+'.weight']
        r=(x@w.transpose(0,2,1).reshape(len(w),-1)).reshape(len(x),2*stride,-1)
        y=np.zeros(((len(x)+1)*stride,r.shape[-1]),np.float32)
        y[:-stride]=r[:,:stride].reshape(-1,r.shape[-1])
        y[stride:]+=r[:,stride:].reshape(-1,r.shape[-1])
        return y[stride//2:-stride//2]+self.w[name+'.bias']

    def render_features(self,phone,hz,seed=440):
        rng=np.random.default_rng(seed)
        mean,logstd=self.encode(phone,hz)
        z=self.reverse_flow(mean+.28*np.exp(logstd)*rng.standard_normal(mean.shape,dtype=np.float32))
        x=self.conv('dec.conv_pre',z)+self.conv('dec.cond',self.speaker)
        phase=np.arange(1,len(x)*480+1)*(math.tau*hz/48000)
        src=(.1*np.sin(phase)+.003*rng.standard_normal(len(phase))).astype('f')
        source=np.tanh(self.conv('dec.m_source.l_linear',src[:,None]))
        for i,(stride,down) in enumerate(zip([12,10,2,2],[40,4,2,1])):
            x=self.up(leaky(x),i,stride)+self.conv('dec.noise_convs.%d'%i,source,s=down)
            total=0
            for j in range(3):
                prefix='dec.resblocks.%d.'%(3*i+j)
                h=x
                for k,dilation in enumerate([1,3,5]):
                    y=self.conv(prefix+'convs1.%d'%k,leaky(h),d=dilation)
                    h=h+self.conv(prefix+'convs2.%d'%k,leaky(y))
                total=total+h
            x=total/3
        return leaky(x,.01)

def vowel_features(content,blend):
    import faiss
    check(INDEX,INDEX_SHA)
    faiss.omp_set_num_threads(1)
    idx=faiss.read_index(str(INDEX))
    points=idx.reconstruct_n(0,idx.ntotal)
    # Full exact neighbors for this small bank of 48k frames.
    exact=faiss.IndexFlatL2(768)
    exact.add(points)
    dist,ids=exact.search(np.ascontiguousarray(content,dtype='f'),8)
    mix=np.maximum(dist,1e-7)**-2
    mix/=mix.sum(1,keepdims=True)
    nearest=np.einsum('ij,ijd->id',mix,points[ids])
    return content+blend*(nearest-content)
