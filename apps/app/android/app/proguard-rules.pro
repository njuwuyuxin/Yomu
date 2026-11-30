# junrar & smbj pull slf4j-api without a concrete SLF4J binding; SLF4J falls back to NOP safely at runtime.
-dontwarn org.slf4j.impl.StaticLoggerBinder
-dontwarn org.slf4j.impl.StaticMDCBinder
-dontwarn org.slf4j.impl.StaticMarkerBinder
# smbj (ADR 0012): keep reflection-loaded security providers & mbassy @Handler event listeners,
# and ignore optional desktop-only JNDI/GSSAPI/EL warnings.
-dontwarn javax.naming.**
-dontwarn javax.el.**
-dontwarn org.ietf.jgss.**
-dontwarn org.bouncycastle.**
-keep class com.hierynomus.security.bc.** { *; }
-keep class com.hierynomus.security.jce.** { *; }
-keep class com.hierynomus.smbj.auth.** { *; }
-keep class net.engio.mbassy.** { *; }
-keepattributes *Annotation*
-keepclassmembers class com.hierynomus.** {
    @net.engio.mbassy.listener.Handler <methods>;
}
