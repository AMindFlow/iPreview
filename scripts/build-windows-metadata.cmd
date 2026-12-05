@echo off
setlocal
if not defined VCToolsInstallDir (
    for /f "usebackq delims=" %%I in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do (
        call "%%I\VC\Auxiliary\Build\vcvars64.bat" >nul
    )
)
if not defined VCToolsInstallDir (
    >&2 echo Visual Studio C++ x64 build tools are required to compile IPreviewMetadataNative.dll.
    exit /b 1
)
cl.exe /nologo /LD /MT /O2 /EHsc /std:c++17 /DIPREVIEW_METADATA_BUILD /I"%~1\include" /Fo"%~dp2Metadata.obj" "%~1\Metadata.cpp" /link /OUT:"%~2" /IMPLIB:"%~dp2IPreviewMetadataNative.lib"
exit /b %errorlevel%
