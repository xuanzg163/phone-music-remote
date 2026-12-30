package local.netease.probe;

import android.Manifest;
import android.app.*;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.provider.Settings;
import android.view.*;
import android.widget.*;
import android.content.*;
import android.content.pm.PackageManager;

public class MainActivity extends Activity {
    static volatile String problem = "";
    private static final int INK=0xff22212a, GRAY=0xff666470, RED=0xffc83d38, PAPER=0xfff6f5f7;
    private TextView radio, mediaStatus, digits, description, help;
    private Button power, grant, revoke;
    private LinearLayout root, verify;
    private String shownCode = "";
    private final Runnable tick = new Runnable() {
        public void run() {
            refresh();
            root.postDelayed(this, 500);
        }
    };

    private int dp(int value) {return Math.round(getResources().getDisplayMetrics().density * value);}
    private GradientDrawable shape(int bg, int radius) {
        GradientDrawable d = new GradientDrawable();
        d.setColor(bg); d.setCornerRadius(dp(radius)); return d;
    }
    private void add(LinearLayout parent, View v, int top) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.topMargin = dp(top); parent.addView(v,lp);
    }
    private LinearLayout card(LinearLayout p,int color) {
        LinearLayout v = new LinearLayout(this);
        v.setOrientation(LinearLayout.VERTICAL);
        v.setBackground(shape(color,21));
        v.setPadding(dp(21),dp(19),dp(21),dp(19));
        add(p,v,16); return v;
    }
    private TextView text(LinearLayout p, String title, int size, int color, boolean bold, int top) {
        TextView v = new TextView(this);
        v.setText(title); v.setTextSize(size); v.setTextColor(color);
        if (bold) v.setTypeface(Typeface.DEFAULT_BOLD);
        v.setLineSpacing(dp(2),1);
        add(p,v,top); return v;
    }
    private Button button(LinearLayout p, String title, boolean bright, View.OnClickListener listener) {
        Button v = new Button(this);
        v.setText(title); v.setTextSize(16); v.setTypeface(Typeface.DEFAULT_BOLD);
        v.setTextColor(bright ? Color.WHITE : INK);
        v.setBackground(shape(bright?RED:0xffeeedf2,14));
        v.setStateListAnimator(null); v.setAllCaps(false); v.setMinHeight(dp(50));
        v.setOnClickListener(listener); add(p,v,14); return v;
    }
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        ScrollView scroll = new ScrollView(this);
        root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL); root.setBackgroundColor(PAPER);
        scroll.addView(root); scroll.setFillViewport(true);
        getWindow().setDecorFitsSystemWindows(false);
        root.setOnApplyWindowInsetsListener((v,insets)->{
            Insets safe = insets.getInsets(WindowInsets.Type.systemBars()|WindowInsets.Type.displayCutout());
            v.setPadding(safe.left+dp(20),safe.top+dp(24),safe.right+dp(20),safe.bottom+dp(28));
            return insets;
        });
        TextView heading = text(root,"手机音乐遥控器",25,INK,true,0);
        heading.setCompoundDrawablesRelativeWithIntrinsicBounds(R.drawable.brand,0,0,0);
        heading.setCompoundDrawablePadding(dp(13)); heading.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout intro = card(root,INK);
        text(intro,"蓝牙助手",14,0xffffada6,true,0);
        radio = text(intro,"尚未开启",22,Color.WHITE,true,6);
        description = text(intro,"",14,0xffdad8e1,false,8);
        power = button(intro,"开启蓝牙助手",true,v -> {
            if (RelayService.current!=null) stopService(new Intent(this,RelayService.class));
            else start();
        });
        verify = card(root,0xffffe7e3);
        text(verify,"确认新控制端",18,INK,true,0);
        digits = text(verify,"",31,RED,true,6);
        digits.setLetterSpacing(.12f);
        text(verify,"仅当 Mac 上也显示相同的数字时才允许。已配对的设备可记住此控制端。",14,GRAY,false,6);
        button(verify,"数字一致，允许连接",true,v -> {
            RelayService r=RelayService.current;
            if(r!=null) r.approve(shownCode);
            refresh();
        });
        button(verify,"拒绝",false,v->{
            RelayService r=RelayService.current;
            if(r!=null)r.deny();
            refresh();
        });
        LinearLayout music = card(root,Color.WHITE);
        text(music,"网易云音乐",18,INK,true,0);
        mediaStatus=text(music,"",15,GRAY,false,7);
        grant=button(music,"设置通知使用权",false,v->explain());
        revoke=button(root,"忘记已授权的控制端",false,v->{
            new AlertDialog.Builder(this).setTitle("忘记此控制端？").setMessage("手机音乐遥控器会断开当前控制连接。下次需要重新确认数字。")
                .setPositiveButton("忘记",(dialog,which)->{
                    RelayService r=RelayService.current;
                    if(r!=null) r.forget();
                    else getSharedPreferences("connections",MODE_PRIVATE).edit().clear().apply();
                    refresh();
                }).setNegativeButton("返回",null).show();
        });
        help=text(root,"",14,GRAY,false,18);
        setContentView(scroll); refresh();
    }
    private void explain() {
        new AlertDialog.Builder(this).setTitle("允许获取播放会话？")
            .setMessage("直连未能拿到完整的播放信息。Android 的通知使用权覆盖范围较广。手机音乐遥控器已关闭各类通知接收，仅查询网易云的播放会话，不解析通知正文。\n\n可以随时在系统设置撤销授权。")
            .setNegativeButton("返回",null).setPositiveButton("前往设置",(dialog,which)->{
                try {
                    Intent i=new Intent(Settings.ACTION_NOTIFICATION_LISTENER_DETAIL_SETTINGS)
                        .putExtra(Settings.EXTRA_NOTIFICATION_LISTENER_COMPONENT_NAME,
                             new ComponentName(this,MusicListener.class).flattenToString());
                    startActivity(i);
                } catch (Exception e) {
                    try {startActivity(new Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS));}
                    catch(Exception ignored) {Toast.makeText(this,"请在系统设置搜索「通知使用权」",Toast.LENGTH_LONG).show();}
                }
            }).show();
    }
    private boolean permitted(){
        return checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE)==PackageManager.PERMISSION_GRANTED &&
                checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT)==PackageManager.PERMISSION_GRANTED;
    }
    private void start(){
        problem="";
        if (!permitted()) {
            requestPermissions(new String[]{Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_ADVERTISE},2);
            return;
        }
        try { startForegroundService(new Intent(this,RelayService.class)); }
        catch (RuntimeException e) {problem="未能开启服务，请稍后重试。";}
    }
    @Override public void onRequestPermissionsResult(int id,String[] permissions,int[] results){
        super.onRequestPermissionsResult(id,permissions,results);
        if (id==2 && permitted()) start();
        else problem="请允许「附近的设备」，然后再开启蓝牙助手。";
    }
    private static void label(TextView v,String value){
        if (!value.contentEquals(v.getText())) v.setText(value);
    }
    private void refresh(){
        RelayService s=RelayService.current;
        boolean active=s!=null;
        label(radio,active?s.radioStatus():"尚未开启");
        label(description,active?s.radioHint():"开启后允许附近设备连接。音乐和音频输出仍留在手机。");
        label(power,active?"停止蓝牙助手":"开启蓝牙助手");
        label(mediaStatus,active?s.media.status():"先在网易云里播放一首歌，开启后自动尝试直连。");
        grant.setVisibility(active && s.media.needsPermission()? View.VISIBLE:View.GONE);
        String code=active?s.pending():"";
        boolean first=shownCode.isEmpty() && !code.isEmpty();
        shownCode=code; label(digits,code);
        verify.setVisibility(code.isEmpty()?View.GONE:View.VISIBLE);
        if(first)verify.post(()->verify.requestRectangleOnScreen(new Rect(0,0,verify.getWidth(),verify.getHeight())));
        revoke.setVisibility((active?s.hasTrust():getSharedPreferences("connections",MODE_PRIVATE).contains("browser"))?View.VISIBLE:View.GONE);
        label(help,problem.isEmpty()?"无需联网、定位或 USB 调试。停止助手后，电脑无法继续读取或控制播放。":problem);
    }
    @Override public void onResume(){super.onResume();root.removeCallbacks(tick);root.post(tick);}
    @Override public void onPause(){root.removeCallbacks(tick);super.onPause();}
}
