REM [H5-B] Manual compile/link recipe (backed up from /tmp 2026-12-28, ledger evening 16/17).
REM Usage: compile_unity9_manual.bat recompiles a single llama unity obj (MSVC 14.44.35207 + SDK 10.0.26100.0, explicit INCLUDE/LIB bypasses vcvars reg.exe blocklist);
REM        link_llama_manual.bat relinks bin/llama.bat (LNK1561 trailing message = benign).
REM CAUTION: ninja mtime has same-second precision issue, if obj does not rebuild after touching source, rm obj to force it. For byte-level verification use grep -ac (strings tool has false positives on PE).
@echo off
set PATH=D:/VisualStudio/2022/BuildTools/VC/Tools/MSVC/14.44.35207/bin/Hostx64/x64;%PATH%
set MSVCINC=D:/VisualStudio/2022/BuildTools/VC/Tools/MSVC/14.44.35207/include
set SDKINC=C:/Program Files (x86)\Windows Kits\10\Include\10.0.26100.0\ucrt;C:/Program Files (x86)\Windows Kits\10\Include\10.0.26100.0\um;C:/Program Files (x86)\Windows Kits\10\Include\10.0.26100.0\shared
set PROJINC=D:/MyWork/WangCai/src/llama/src;D:/MyWork/WangCai/src/llama/build/src;D:/MyWork/WangCai/src/llama/include;D:/MyWork/WangCai/src/llama/ggml/include
set INCLUDE=%PROJINC%;%SDKINC%;%MSVCINC%
set LIB=D:/VisualStudio/2022/BuildTools/VC/Tools/MSVC/14.44.35207/lib/x64;C:/Program Files (x86)\Windows Kits\10\Lib\10.0.26100.0\ucrt\x64;C:/Program Files (x86)\Windows Kits\10\Lib\10.0.26100.0\um\x64
cd /d D:/MyWork/WangCai/src/llama/build
cl -nologo -TP -DGGML_BACKEND_SHARED -DGGML_SHARED -DGGML_USE_CPU -DGGML_USE_OPENVINO -DLLAMA_BUILD -DLLAMA_SHARED -D_CRT_SECURE_NO_WARNINGS -Dllama_EXPORTS /DWIN32 /D_WINDOWS /EHsc /O2 /Ob2 /DNDEBUG -std:c++17 -MD /utf-8 /bigobj -FoD:/MyWork/WangCai/src/llama/build/src/CMakeFiles/llama.dir/Unity/unity_9_cxx.cxx.obj -FdD:/MyWork/WangCai/src/llama/build/src/CMakeFiles/llama.dir/ src\CMakeFiles\llama.dir\Unity\unity_9_cxx.cxx
echo EXIT=%ERRORLEVEL%
