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

# mobile_scanner / MLKit 条码识别
-keep class dev.steenbakker.mobile_scanner.** { *; }
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.** { *; }
-dontwarn dev.steenbakker.mobile_scanner.**
-dontwarn com.google.mlkit.**
-dontwarn com.google.android.gms.**

# Kotlin 协程与元数据
-keepattributes *Annotation*, Signature, InnerClasses, EnclosingMethod
-keep class kotlinx.coroutines.** { *; }
-dontwarn kotlinx.coroutines.**
