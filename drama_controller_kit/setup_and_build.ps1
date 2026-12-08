# Drama Sound Controller - creates the Flutter project, adds the code,
# sets Android permissions, then builds the Windows EXE and the Android APK.
#
# Run from PowerShell inside this folder:
#   powershell -ExecutionPolicy Bypass -File .\setup_and_build.ps1

$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot

function Check($what) {
  if ($LASTEXITCODE -ne 0) { throw "STEP FAILED: $what" }
}

Write-Host '1/6  Creating Flutter project...' -ForegroundColor Cyan
flutter create --platforms=windows,android --project-name drama_controller --org com.drama drama_controller
Check 'flutter create'

Write-Host '2/6  Copying app code...' -ForegroundColor Cyan
Copy-Item "$PSScriptRoot\app_files\*.dart" "$PSScriptRoot\drama_controller\lib\" -Force

Set-Location "$PSScriptRoot\drama_controller"

Write-Host '3/6  Installing packages...' -ForegroundColor Cyan
flutter pub add audioplayers path_provider shared_preferences file_picker:^13.3.2 universal_ble:^3.4.1
Check 'flutter pub add'

Write-Host '4/6  Adding Android Bluetooth permissions...' -ForegroundColor Cyan
$manifest = "$PSScriptRoot\drama_controller\android\app\src\main\AndroidManifest.xml"
$text = [IO.File]::ReadAllText($manifest)
if ($text -notmatch 'BLUETOOTH_SCAN') {
  $perms = @'
    <uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
    <uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION" android:maxSdkVersion="28" />
    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.BLUETOOTH_SCAN" android:usesPermissionFlags="neverForLocation" />
    <uses-feature android:name="android.hardware.bluetooth_le" android:required="false" />

'@
  $text = $text.Replace('<application', $perms + '    <application')
  [IO.File]::WriteAllText($manifest, $text)
}

Write-Host '5/6  Building Windows EXE (this takes a few minutes)...' -ForegroundColor Cyan
flutter build windows --release
Check 'flutter build windows'

Write-Host '6/6  Building Android APK (this takes a few minutes)...' -ForegroundColor Cyan
flutter build apk --release
Check 'flutter build apk'

Write-Host ''
Write-Host 'DONE.' -ForegroundColor Green
Write-Host 'Windows app folder: drama_controller\build\windows\x64\runner\Release  (copy the WHOLE folder)'
Write-Host 'Android APK:        drama_controller\build\app\outputs\flutter-apk\app-release.apk'
