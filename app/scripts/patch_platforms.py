#!/usr/bin/env python3
"""Add native BLE permissions to the platform scaffolds made by flutter create."""
from pathlib import Path
import plistlib
import re

ROOT = Path(__file__).resolve().parent.parent

android = ROOT / 'android/app/src/main/AndroidManifest.xml'
if android.exists():
    data = android.read_text()
    if 'android.permission.BLUETOOTH_SCAN' not in data:
        lines = '''    <uses-feature android:name="android.hardware.bluetooth_le" android:required="false" />
    <uses-permission android:name="android.permission.BLUETOOTH_SCAN" android:usesPermissionFlags="neverForLocation" />
    <uses-permission android:name="android.permission.BLUETOOTH_CONNECT" />
    <uses-permission android:name="android.permission.BLUETOOTH" android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.BLUETOOTH_ADMIN" android:maxSdkVersion="30" />
    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION" android:maxSdkVersion="30" />
'''
        data = data.replace('    <application', lines + '    <application', 1)
        android.write_text(data)

for file in (ROOT/'android/app/build.gradle.kts', ROOT/'android/app/build.gradle'):
    if file.exists():
        build = file.read_text()
        if file.suffix == '.kts':
            build = re.sub(r'\bminSdk\s*=\s*flutter\.minSdkVersion', 'minSdk = 23', build)
        else:
            build = re.sub(r'\bminSdkVersion\s+flutter\.minSdkVersion', 'minSdkVersion 23', build)
        file.write_text(build)

for file in (ROOT/'ios/Runner/Info.plist', ROOT/'macos/Runner/Info.plist'):
    if file.exists():
        with file.open('rb') as f:
            info = plistlib.load(f)
        info['NSBluetoothAlwaysUsageDescription'] = (
            'CARE:SENSE 앱은 ESP32 웨어러블 센서의 데이터를 읽기 위해 블루투스를 사용합니다.')
        with file.open('wb') as f:
            plistlib.dump(info, f, sort_keys=False)

for file in (ROOT/'macos/Runner/DebugProfile.entitlements',
             ROOT/'macos/Runner/Release.entitlements'):
    if file.exists():
        with file.open('rb') as f:
            info = plistlib.load(f)
        info['com.apple.security.device.bluetooth'] = True
        with file.open('wb') as f:
            plistlib.dump(info, f, sort_keys=False)

print('BLE permissions updated (Android / iOS / macOS where present).')
