# SDK 1.103 calls these Java TLS adapters by name from JNI. Keep the class as
# well as its entry points; keeping members alone lets R8 remove the class.
# These are the official SDK 1.113 consumer rules for the same ABI entry points.
-keep,includedescriptorclasses class dev.globalsend.sdk.PlatformBatchExchange {
    static int sendDispatch(long,long,long,byte[],byte[],byte[],int,int,int,int,dev.globalsend.sdk.CenterClient$RevocationBridge,dev.globalsend.sdk.PlatformLinkExchange$Connector,int[]);
    static int sendDispatchForRelay(long,long,long,byte[],byte[],byte[],int,int,int,int,dev.globalsend.sdk.CenterClient$RevocationBridge,dev.globalsend.sdk.PlatformLinkExchange$Connector,int[]);
    static int sendRankedDispatch(long,long,long,byte[],byte[],byte[],int,int,int,int,dev.globalsend.sdk.CenterClient$RevocationBridge,dev.globalsend.sdk.PlatformLinkExchange$Connector,int[],boolean);
}
