# Renderer goldens

Golden files are per platform: `goldens/<name>_linux.png`, `_android.png`,
`_mac.png`; a run on a platform whose golden is missing fails on purpose.

Capture the golden of the platform you are on:

    sh test/render/capture_goldens.sh

Android frames are captured on the device (`sh test/render/capture_goldens.sh
android <device-id>`, needs `BC_ANDROID_PACKAGE`); the Mac golden is captured on
the Mac by the mac role.
