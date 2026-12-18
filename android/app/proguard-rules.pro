# Flutter embedding & plugin keep rules for R8 shrinking
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-keep class com.internal.noadoffice.no_ad_office.MainActivity { *; }

# Keep pdfx and webview_flutter entry points invoked via Pigeon / JS interface
-keep class io.scer.pdfx.** { *; }
-keep class io.flutter.plugins.webviewflutter.** { *; }
-keepclassmembers class * {
    @android.webkit.JavascriptInterface <methods>;
}

# Keep Flutter wrapper annotations
-keepattributes *Annotation*
-dontwarn io.flutter.embedding.**
