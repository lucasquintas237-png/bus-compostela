package app.buscompostela.santiago;

import android.os.Bundle;
import com.getcapacitor.BridgeActivity;

public class MainActivity extends BridgeActivity {
    @Override
    public void onCreate(Bundle savedInstanceState) {
        registerPlugin(BusAlertsPlugin.class);
        super.onCreate(savedInstanceState);
    }
}
