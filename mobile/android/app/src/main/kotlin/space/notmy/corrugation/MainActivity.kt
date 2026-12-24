package space.notmy.corrugation

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "corrugation/label_camera",
            LabelCameraFactory(this, flutterEngine.dartExecutor.binaryMessenger),
        )
        // A channel has one listener at a time: one to follow along, one to ask once.
        for (name in listOf("corrugation/wifi", "corrugation/wifi/now")) {
            EventChannel(flutterEngine.dartExecutor.binaryMessenger, name)
                .setStreamHandler(WifiNames(this))
        }
    }
}
