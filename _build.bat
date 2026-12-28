@echo off
cd /d D:/MyWork/WangCai/tools
call "D:/VisualStudio/2022/BuildTools/VC/Auxiliary/Build/vcvars64.bat" >nul
cl /O2 /fp:fast /openmp /EHsc /Fe:mem_bw_test.exe mem_bw_test.cpp 2>&1
