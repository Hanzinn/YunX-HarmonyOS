@echo off
setlocal
set "DEVECO=D:\Program Files\Huawei\DevEco Studio"
set "JAVA_HOME=%DEVECO%\jbr"
set "DEVECO_SDK_HOME=%DEVECO%\sdk"
set "PATH=%DEVECO%\jbr\bin;%DEVECO%\tools\node;%DEVECO%\tools\ohpm\bin;%PATH%"
pushd "%~dp0"
node "%DEVECO%\tools\hvigor\bin\hvigorw.js" %* --no-daemon
set "CODE=%ERRORLEVEL%"
popd
exit /b %CODE%
