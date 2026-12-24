#!/usr/bin/env bash
set -e

SDK_DIR="$HOME/.android-sdk-min"
BUILD_TOOLS="34.0.0"
PLATFORM="android-34"
PKG="com.bingo.caller"
APK_OUT="$(pwd)/bingo-caller.apk"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

command -v javac >/dev/null || { echo "ERROR: javac not found. sudo pacman -S jdk-openjdk"; exit 1; }
command -v zip >/dev/null   || { echo "ERROR: zip not found. sudo pacman -S zip"; exit 1; }
[ -f index.html ]           || { echo "ERROR: index.html not found in $(pwd)"; exit 1; }

if [ ! -d "$SDK_DIR/cmdline-tools/latest/bin" ]; then
  echo "→ Downloading Android command-line tools..."
  mkdir -p "$SDK_DIR/cmdline-tools"
  cd /tmp
  curl -sLO https://dl.google.com/android/repository/commandlinetools-linux-11076708_latest.zip
  unzip -qo commandlinetools-linux-11076708_latest.zip
  mv cmdline-tools "$SDK_DIR/cmdline-tools/latest"
  rm commandlinetools-linux-11076708_latest.zip
  cd - >/dev/null
fi
export ANDROID_HOME="$SDK_DIR"
export PATH="$SDK_DIR/cmdline-tools/latest/bin:$PATH"

echo "→ Accepting licenses..."
yes | sdkmanager --licenses >/dev/null 2>&1 || true
echo "→ Installing build-tools $BUILD_TOOLS and platform $PLATFORM..."
sdkmanager "build-tools;$BUILD_TOOLS" "platforms;$PLATFORM" "platform-tools" >/dev/null

AAPT2="$SDK_DIR/build-tools/$BUILD_TOOLS/aapt2"
D8="$SDK_DIR/build-tools/$BUILD_TOOLS/d8"
ZIPALIGN="$SDK_DIR/build-tools/$BUILD_TOOLS/zipalign"
APKSIGNER="$SDK_DIR/build-tools/$BUILD_TOOLS/apksigner"
ANDROID_JAR="$SDK_DIR/platforms/$PLATFORM/android.jar"

echo "→ Building APK..."
SRC="$WORK/src"
mkdir -p "$SRC/assets" "$SRC/res/values" "$SRC/res/drawable" "$WORK/gen" "$WORK/classes"

cp index.html "$SRC/assets/index.html"

cat > "$SRC/AndroidManifest.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="$PKG">
    <uses-feature android:name="android.software.leanback" android:required="false"/>
    <uses-feature android:name="android.hardware.touchscreen" android:required="false"/>
    <application android:label="Bingo Caller" android:banner="@drawable/banner"
        android:theme="@android:style/Theme.NoTitleBar.Fullscreen">
        <activity android:name=".MainActivity" android:exported="true"
            android:configChanges="orientation|screenSize|keyboardHidden"
            android:screenOrientation="landscape">
            <intent-filter>
                <action android:name="android.intent.action.MAIN"/>
                <category android:name="android.intent.category.LAUNCHER"/>
                <category android:name="android.intent.category.LEANBACK_LAUNCHER"/>
            </intent-filter>
        </activity>
    </application>
</manifest>
EOF

cat > "$SRC/res/values/strings.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<resources><string name="app_name">Bingo Caller</string></resources>
EOF

cat > "$SRC/res/drawable/banner.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android"
    android:shape="rectangle">
    <solid android:color="#0a0a0a"/>
    <size android:width="320dp" android:height="180dp"/>
</shape>
EOF

cat > "$SRC/MainActivity.java" <<'EOF'
package com.bingo.caller;
import android.app.Activity;
import android.os.Bundle;
import android.view.KeyEvent;
import android.view.Window;
import android.view.WindowManager;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.webkit.WebSettings;

public class MainActivity extends Activity {
    WebView wv;
    @Override protected void onCreate(Bundle s) {
        super.onCreate(s);
        requestWindowFeature(Window.FEATURE_NO_TITLE);
        getWindow().setFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN,
                             WindowManager.LayoutParams.FLAG_FULLSCREEN);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        wv = new WebView(this);
        WebSettings st = wv.getSettings();
        st.setJavaScriptEnabled(true);
        st.setDomStorageEnabled(true);
        st.setMediaPlaybackRequiresUserGesture(false);
        wv.setWebViewClient(new WebViewClient());
        setContentView(wv);
        wv.loadUrl("file:///android_asset/index.html");
    }
    @Override public boolean onKeyDown(int code, KeyEvent e) {
        String js = null;
        if (code == KeyEvent.KEYCODE_DPAD_CENTER || code == KeyEvent.KEYCODE_ENTER)
            js = "document.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter'}))";
        else if (code == KeyEvent.KEYCODE_BACK)
            js = "document.dispatchEvent(new KeyboardEvent('keydown',{key:'Backspace'}))";
        else if (code == KeyEvent.KEYCODE_DPAD_LEFT)
            js = "document.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowLeft'}))";
        else if (code == KeyEvent.KEYCODE_DPAD_RIGHT)
            js = "document.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowRight'}))";
        else if (code == KeyEvent.KEYCODE_MEDIA_PLAY || code == KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
            js = "document.dispatchEvent(new KeyboardEvent('keydown',{key:' '}))";
        if (js != null) { wv.evaluateJavascript(js, null); return true; }
        return super.onKeyDown(code, e);
    }
}
EOF

cd "$SRC"

echo "  → compiling resources..."
$AAPT2 compile --dir res -o "$WORK/res.zip"

echo "  → linking resources..."
$AAPT2 link \
  -o "$WORK/app.unsigned.apk" \
  -I "$ANDROID_JAR" \
  --manifest AndroidManifest.xml \
  --java "$WORK/gen" \
  --auto-add-overlay \
  --min-sdk-version 21 \
  --target-sdk-version 34 \
  "$WORK/res.zip"

R_JAVA=$(find "$WORK/gen" -name R.java | head -n1)
[ -n "$R_JAVA" ] || { echo "ERROR: R.java not generated"; exit 1; }

echo "  → compiling Java..."
javac --release 11 \
  -classpath "$ANDROID_JAR" \
  -d "$WORK/classes" \
  MainActivity.java "$R_JAVA"

echo "  → dexing..."
CLASS_FILES=$(find "$WORK/classes" -name '*.class')
[ -n "$CLASS_FILES" ] || { echo "ERROR: no .class files produced"; exit 1; }
# shellcheck disable=SC2086
$D8 --lib "$ANDROID_JAR" --min-api 21 --output "$WORK" $CLASS_FILES

echo "  → packaging APK..."
cd "$WORK"
cp app.unsigned.apk app.withdex.apk
zip -q -j app.withdex.apk classes.dex
cd "$SRC"
zip -q -r "$WORK/app.withdex.apk" assets/

echo "  → aligning..."
$ZIPALIGN -f 4 "$WORK/app.withdex.apk" "$WORK/app.aligned.apk"

KEYSTORE="$HOME/.android-debug.keystore"
if [ ! -f "$KEYSTORE" ]; then
  keytool -genkeypair -v -keystore "$KEYSTORE" -storepass android -keypass android \
    -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=Debug,OU=Debug,O=Debug,L=Debug,ST=Debug,C=US" >/dev/null
fi

echo "  → signing..."
$APKSIGNER sign --ks "$KEYSTORE" --ks-pass pass:android --key-pass pass:android \
  --ks-key-alias androiddebugkey --out "$APK_OUT" "$WORK/app.aligned.apk"

echo ""
echo "✓ Done: $APK_OUT"
ls -lh "$APK_OUT"
