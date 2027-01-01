# ET Mirror（ETOS）Android 加固规则
# Flutter 引擎与嵌入层
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.**

# flutter_webrtc（通过 JNI 与 WebRTC 交互，类名不能被裁剪/混淆）
-keep class com.cloudwebrtc.webrtc.** { *; }
-keep class org.webrtc.** { *; }
-dontwarn com.cloudwebrtc.webrtc.**
-dontwarn org.webrtc.**

# camera（CameraX）与纯 Dart zxing2 扫码：不引入 ML Kit / barhopper 原生库，
# CameraX 所需规则由其 AAR consumer-rules 提供，无需额外 keep。

# Kotlin 协程与元数据
-keepattributes *Annotation*, Signature, InnerClasses, EnclosingMethod
-keep class kotlinx.coroutines.** { *; }
-dontwarn kotlinx.coroutines.**
