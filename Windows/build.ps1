$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
python -B -m unittest -v test_core test_speech test_behavior test_portability
if ($LASTEXITCODE -ne 0) { throw "Tests failed" }
python -B app.py --check
if ($LASTEXITCODE -ne 0) { throw "Public resource preflight failed" }
python release_version.py --write-pe build/version-info.txt
if ($LASTEXITCODE -ne 0) { throw "Version metadata failed" }
# Optional packaging: install PyInstaller separately after checking license.
python -m PyInstaller --noconfirm --onedir --windowed --name DafeiyuWindows --version-file build/version-info.txt --add-data "../VERSION;." --add-data "fishy_worker.py;." --add-data "fishy-manifest.json;." --add-data "../Assets/Whale.png;." app.py
if ($LASTEXITCODE -ne 0) { throw "App packaging failed" }
python -m PyInstaller --noconfirm --onedir --name dafeiyu-mcp --version-file build/version-info.txt --add-data "../VERSION;." mcp.py
if ($LASTEXITCODE -ne 0) { throw "MCP packaging failed" }
# Copy only explicitly reviewed public-domain score files; do not copy private data.
$scores = @("bach847","bach848","bach849","blackkeys","brahms10","canon","chopin284","clair","elise","entertainer","foreign","handel585","impromptu2","impromptu3","maple","moment3","mozart2","pineapple","reverie","revolution","waterfall","woo55","bach850","bach854","bach855","pathetique2","arabesque1","kinderszenen5","ases","searchlight")
New-Item -ItemType Directory -Force dist/DafeiyuWindows/_internal/Scores | Out-Null
foreach ($score in $scores) { Copy-Item "../Assets/Scores/$score.json" dist/DafeiyuWindows/_internal/Scores }
Copy-Item ../Assets/Scores/SOURCES*.md dist/DafeiyuWindows/_internal/Scores

Copy-Item install_fishy.py,protocol.py,fishy-manifest.json dist/DafeiyuWindows

# Include the already reviewed portrait attribution and project terms in the portable preview.
Copy-Item ../THIRD_PARTY_NOTICES.md,../LICENSE,README.md dist/DafeiyuWindows
