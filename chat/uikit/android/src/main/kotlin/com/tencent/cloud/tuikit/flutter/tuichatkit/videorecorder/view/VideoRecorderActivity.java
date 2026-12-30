// Copyright (c) 2022 Tencent. All rights reserved.
// Author: eddardliu

package com.tencent.cloud.tuikit.flutter.tuichatkit.videorecorder.view;
import android.content.Context;
import android.content.pm.ActivityInfo;
import android.content.res.Configuration;
import android.graphics.Color;
import android.os.Build;
import android.os.Bundle;
import android.util.Log;
import android.view.View;
import android.view.Window;
import android.view.WindowManager;
import androidx.annotation.Nullable;
import androidx.appcompat.app.AppCompatActivity;
import com.tencent.cloud.tuikit.flutter.tuichatkit.R;
import com.tencent.cloud.tuikit.flutter.tuichatkit.videorecorder.utils.VideoRecorderResourceUtils;

/** 承载聊天和相册共用的全屏拍摄、录制与预览界面。 */
public class VideoRecorderActivity extends AppCompatActivity {

    private final String TAG = VideoRecorderActivity.class.getSimpleName() + "_" + hashCode();

    /** 录制控件和画布都从窗口读取字号，仅覆盖字体倍率，保留语言与夜间主题。 */
    @Override
    protected void attachBaseContext(Context newBase) {
        Configuration fontConfig = new Configuration();
        fontConfig.fontScale = 1f;
        super.attachBaseContext(newBase.createConfigurationContext(fontConfig));
    }

    @Override
    protected void onCreate(@Nullable Bundle savedInstanceState) {
        Log.i(TAG, "onCreate");
        VideoRecorderResourceUtils.setContext(this);
        super.onCreate(savedInstanceState);
        setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_PORTRAIT);
        initStatusBar();
        setContentView(R.layout.video_recorder_activity);
        VideoRecorderFragment fragment = new VideoRecorderFragment(this);
        fragment.setArguments(getIntent().getExtras());
        getSupportFragmentManager()
                .beginTransaction()
                .add(R.id.fl_record_fragment_container, fragment)
                .commit();
    }

    private void initStatusBar() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            Window window = getWindow();
            window.clearFlags(WindowManager.LayoutParams.FLAG_TRANSLUCENT_STATUS);
            window.getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                    | View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR
                    | View.SYSTEM_UI_FLAG_LOW_PROFILE
                    | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                    | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                    | View.SYSTEM_UI_FLAG_LAYOUT_STABLE);
            window.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS);
            window.setStatusBarColor(Color.TRANSPARENT);
        }
    }

    @Override
    protected void onResume() {
        super.onResume();
        initStatusBar();
    }
}
