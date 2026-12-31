# 保护 Shizuku UserService 与 AIDL 接口不被 R8 混淆或裁剪
-keep class com.stardewnw.stardew_nw.SmapiFileService { *; }
-keep class com.stardewnw.stardew_nw.ISmapiFileService { *; }
-keep class com.stardewnw.stardew_nw.ISmapiFileService$** { *; }
-keep class rikka.shizuku.** { *; }
-keep class moe.shizuku.** { *; }
