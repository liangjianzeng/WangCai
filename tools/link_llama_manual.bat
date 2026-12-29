REM [H5-B] Manual llama.dll relink recipe (backed up from Temp 2026-12-28).
REM Usage: cmd //c link_llama_manual.bat  (run from repo root; LNK1561 trailing message = benign).
@echo off
set PATH=D:/VisualStudio/2022/BuildTools/VC/Tools/MSVC/14.44.35207/bin/Hostx64/x64;%PATH%
set MSVCINC=D:/VisualStudio/2022/BuildTools/VC/Tools/MSVC/14.44.35207/include
set SDKINC=C:/Program Files (x86)\Windows Kits\10\Include\10.0.26100.0\ucrt;C:/Program Files (x86)\Windows Kits\10\Include\10.0.26100.0\um;C:/Program Files (x86)\Windows Kits\10\Include\10.0.26100.0\shared
set PROJINC=D:/MyWork/WangCai/src/llama/src;D:/MyWork/WangCai/src/llama/build/src;D:/MyWork/WangCai/src/llama/include;D:/MyWork/WangCai/src/llama/ggml/include
set INCLUDE=%PROJINC%;%SDKINC%;%MSVCINC%
set LIB=D:/VisualStudio/2022/BuildTools/VC/Tools/MSVC/14.44.35207/lib/x64;C:/Program Files (x86)\Windows Kits\10\Lib\10.0.26100.0\ucrt\x64;C:/Program Files (x86)\Windows Kits\10\Lib\10.0.26100.0\um\x64
cd /d D:/MyWork/WangCai/src/llama/build
set OBJ=src\CMakeFiles\llama.dir\Unity\unity_0_cxx.cxx.obj src\CMakeFiles\llama.dir\Unity\unity_1_cxx.cxx.obj src\CMakeFiles\llama.dir\Unity\unity_2_cxx.cxx.obj src\CMakeFiles\llama.dir\Unity\unity_3_cxx.cxx.obj src\CMakeFiles\llama.dir\Unity\unity_4_cxx.cxx.obj src\CMakeFiles\llama.dir\Unity\unity_5_cxx.cxx.obj src\CMakeFiles\llama.dir\Unity\unity_6_cxx.cxx.obj src\CMakeFiles\llama.dir\Unity\unity_7_cxx.cxx.obj src\CMakeFiles\llama.dir\Unity\unity_8_cxx.cxx.obj src\CMakeFiles\llama.dir\Unity\unity_9_cxx.cxx.obj src\CMakeFiles\llama.dir\Unity\unity_10_cxx.cxx.obj
set O=src\CMakeFiles\llama.dir
set OBJS=%OBJ% %O%\llama.cpp.obj %O%\llama-adapter.cpp.obj %O%\llama-arch.cpp.obj %O%\llama-batch.cpp.obj %O%\llama-chat.cpp.obj %O%\llama-context.cpp.obj %O%\llama-cparams.cpp.obj %O%\llama-grammar.cpp.obj %O%\llama-graph.cpp.obj %O%\llama-hparams.cpp.obj %O%\llama-impl.cpp.obj %O%\llama-io.cpp.obj %O%\llama-kv-cache.cpp.obj %O%\llama-kv-cache-iswa.cpp.obj %O%\llama-kv-cache-dsa.cpp.obj %O%\llama-kv-cache-dsa-iswa.cpp.obj %O%\llama-kv-cache-msa.cpp.obj %O%\llama-kv-cache-dsv4.cpp.obj %O%\llama-memory.cpp.obj %O%\llama-moe-cache.cpp.obj %O%\llama-memory-hybrid.cpp.obj %O%\llama-memory-hybrid-iswa.cpp.obj %O%\llama-memory-hybrid-idx.cpp.obj %O%\llama-memory-recurrent.cpp.obj %O%\llama-mmap.cpp.obj %O%\llama-model-loader.cpp.obj %O%\llama-model-saver.cpp.obj %O%\llama-model.cpp.obj %O%\llama-quant.cpp.obj %O%\llama-sampler.cpp.obj %O%\llama-vocab.cpp.obj %O%\unicode-data.cpp.obj %O%\unicode.cpp.obj
link -nologo -LLT-Machine:X64 -OUT:bin\llama.dll -IMPLIB:src\llama.lib -MACHINE:X64 -INCREMENTAL:NO -DLL %OBJS% /LIBPATH:ggml\src /LIBPATH:ggml\src\ggml-openvino /LIBPATH:bin ggml\src\ggml.lib ggml\src\ggml-cpu.lib ggml\src\ggml-openvino\ggml-openvino.lib ggml\src\ggml-base.lib kernel32.lib user32.lib gdi32.lib winspool.lib shell32.lib ole32.lib oleaut32.lib uuid.lib comdlg32.lib advapi32.lib
echo EXIT=%ERRORLEVEL%
