import unittest,random
from behavior import Desktop,Rect,Motion,plan,dock,safe,routes,PET,recall

class BehaviorTests(unittest.TestCase):
    def setUp(self):
        self.work=Rect(-1600,80,1600,850)
        self.desktop=Desktop(self.work,(Rect(-1190,115,680,510),),60)
    def test_negative_monitor_tab_and_recall(self):
        tab,side=dock(self.work,self.desktop.obstacles)
        self.assertTrue(tab.inside(self.work))
        self.assertIn(tab.x,(self.work.x,self.work.right-tab.w))
        self.assertTrue(safe(recall(self.desktop,tab,side),self.desktop))
    def test_maximized_uses_small_tab_only(self):
        full=Desktop(self.work,(self.work,),120)
        tab,side=dock(full.work,full.obstacles)
        self.assertTrue(tab.inside(full.work))
        self.assertEqual(tab.w,22)
        self.assertIsNone(plan(full,tab,side,random.Random(0)))
        m=Motion(random.Random(1));m.tick(full,0)
        for i in range(1,5):
            cmd=m.tick(full,100*i)
            self.assertTrue(cmd is None or cmd[0]=="tab")
            self.assertEqual(m.state,"hidden")
    def test_swept_path_never_crosses_window(self):
        desktop=Desktop(Rect(0,0,1200,900),(Rect(420,0,350,900),),90)
        a,b=Rect(0,0,*PET),Rect(880,0,*PET)
        self.assertTrue(safe(a,desktop));self.assertTrue(safe(b,desktop))
        self.assertEqual(routes(a,b,desktop),[])
    def test_cycle_peek_walk_rest_retreat_hidden(self):
        m=Motion(random.Random(3))
        self.assertEqual(m.tick(self.desktop,0)[0],"tab")
        t=100.0;stages=[]
        for _ in range(500):
            r=m.tick(self.desktop,t)
            stages.append(m.state)
            if r and r[0] in ("peek","full"):
                self.assertTrue(safe(r[1],self.desktop));self.assertFalse(any(r[1].intersects(x) for x in self.desktop.obstacles))
            if m.state=="hidden":break
            t+=.12
        self.assertIn("peeking",stages)
        self.assertIn("strolling",stages)
        self.assertIn("resting",stages)
        self.assertIn("retreating",stages)
        self.assertEqual(m.state,"hidden")
    def test_active_busy_and_unknown_suppress_peek(self):
        for desc,busy in ((Desktop(self.work,(),1),False),(Desktop(self.work,(),120,False),False),(self.desktop,True)):
            m=Motion(random.Random(4));m.tick(desc,0)
            self.assertIsNone(m.tick(desc,100,busy=busy));self.assertEqual(m.state,"hidden")
    def test_active_user_retracts_excursion(self):
        m=Motion(random.Random(4));m.tick(self.desktop,0)
        self.assertEqual(m.tick(self.desktop,100)[0],"peek")
        self.assertEqual(m.tick(Desktop(self.work,self.desktop.obstacles,0),100.1)[0],"tab")
        self.assertEqual(m.state,"hidden")
    def test_new_window_retracts_excursion(self):
        m=Motion(random.Random(4));m.tick(self.desktop,0);m.tick(self.desktop,100)
        moved=Desktop(self.work,self.desktop.obstacles+(m.rect,),120)
        self.assertEqual(m.tick(moved,100.1)[0],"tab")
    def test_monitor_change_retracts_excursion(self):
        m=Motion(random.Random(4));m.tick(self.desktop,0);m.tick(self.desktop,100)
        changed=Desktop(Rect(0,0,1024,720),(),90)
        mode,r,_=m.tick(changed,100.1)
        self.assertEqual(mode,"tab");self.assertTrue(r.inside(changed.work))
    def test_manual_explicit_recall_holds_performance(self):
        m=Motion(random.Random(3));m.tick(self.desktop,0)
        self.assertEqual(m.expose(self.desktop,1)[0],"full")
        self.assertIsNone(m.tick(self.desktop,100,busy=True))
        self.assertEqual(m.state,"manual")
        self.assertIsNone(m.tick(self.desktop,119))
        self.assertEqual(m.tick(self.desktop,121)[0],"tab")
    def test_performance_during_autonomous_peek_retracts(self):
        m=Motion(random.Random(3));m.tick(self.desktop,0);m.tick(self.desktop,100)
        self.assertEqual(m.tick(self.desktop,100.1,busy=True)[0],"tab")
    def test_roam_disabled(self):
        m=Motion(random.Random(3));m.tick(self.desktop,0);m.enabled=False
        self.assertIsNone(m.tick(self.desktop,999));self.assertEqual(m.state,"hidden")
    def test_manual_drag_on_secondary_monitor(self):
        m=Motion(random.Random(3));m.tick(self.desktop,0)
        m.expose(self.desktop,1)
        secondary=Desktop(Rect(0,-600,1600,800),(),0)
        moved=Rect(70,-550,*PET);m.manual_at(moved,secondary,10)
        self.assertEqual(m.rect,moved);self.assertIsNone(m.tick(secondary,11,interacting=True))
        self.assertEqual(m.tick(secondary,32)[0],"tab")

if __name__=="__main__":unittest.main()
