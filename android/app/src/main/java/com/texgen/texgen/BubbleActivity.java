package com.texgen.texgen;

import com.texgen.tgshortcut.NativeBubble;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode;

/** Transparent window that shows the real chat (Dart entry point bubbleChatMain) over other apps. */
public class BubbleActivity extends FlutterActivity {
    @Override
    public String getDartEntrypointFunctionName() {
        return "bubbleChatMain";
    }

    @Override
    public BackgroundMode getBackgroundMode() {
        return BackgroundMode.transparent;
    }

    @Override
    protected void onResume() {
        super.onResume();
        NativeBubble.setPanel(this, true);
    }

    @Override
    protected void onDestroy() {
        NativeBubble.setPanel(this, false);
        super.onDestroy();
    }
}
