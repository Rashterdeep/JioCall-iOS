#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PJSipEngineRegState) {
    PJSipEngineRegStateUnregistered = 0,
    PJSipEngineRegStateRegistering = 1,
    PJSipEngineRegStateRegistered = 2,
    PJSipEngineRegStateFailed = 3,
};

typedef NS_ENUM(NSInteger, PJSipEngineCallState) {
    PJSipEngineCallStateNull = 0,
    PJSipEngineCallStateCalling = 1,
    PJSipEngineCallStateIncoming = 2,
    PJSipEngineCallStateEarly = 3,
    PJSipEngineCallStateConnecting = 4,
    PJSipEngineCallStateConfirmed = 5,
    PJSipEngineCallStateDisconnected = 6,
};

@protocol PJSipEngineDelegate <NSObject>
- (void)sipEngineDidChangeRegistrationState:(PJSipEngineRegState)state
                                 statusCode:(NSInteger)statusCode
                                     reason:(NSString *)reason;

- (void)sipEngineDidReceiveIncomingCallWithId:(int32_t)callId
                                    remoteUri:(NSString *)remoteUri;

- (void)sipEngineDidChangeCallState:(int32_t)callId
                              state:(PJSipEngineCallState)state
                         statusCode:(NSInteger)statusCode
                             reason:(NSString *)reason
                          codecName:(NSString *)codecName;

- (void)sipEngineDidLogMessage:(NSString *)direction
                       summary:(NSString *)summary
                        detail:(NSString *)detail;
@end

@interface PJSipAccountParams : NSObject
@property (nonatomic, copy) NSString *idUri;
@property (nonatomic, copy) NSString *registrarUri;
@property (nonatomic, copy) NSString *proxyUri;
@property (nonatomic, copy) NSString *username;
@property (nonatomic, copy) NSString *password;
@property (nonatomic, copy) NSString *realm;
@property (nonatomic, copy) NSString *instanceId;
@property (nonatomic, copy) NSString *userAgent;
@property (nonatomic, copy) NSString *transport; // "udp", "tcp", "tls"
@property (nonatomic, assign) NSInteger registerRefreshSec;
@property (nonatomic, assign) NSInteger keepAliveSec;
@property (nonatomic, assign) BOOL isJio;
@property (nonatomic, assign) BOOL hideCallerId;
@end

@interface PJSipEngine : NSObject

@property (nonatomic, weak, nullable) id<PJSipEngineDelegate> delegate;
@property (nonatomic, readonly) BOOL isStarted;
@property (nonatomic, readonly) BOOL hasAccount;

+ (instancetype)shared;

- (BOOL)startWithUserAgent:(NSString *)userAgent
           preferredCodecs:(NSArray<NSString *> *)codecs
          echoCancellation:(BOOL)echoCancellation
                     error:(NSError * _Nullable * _Nullable)error;

- (BOOL)registerAccount:(PJSipAccountParams *)params
                  error:(NSError * _Nullable * _Nullable)error;

- (void)unregisterAccount;
- (void)refreshRegistration;
- (void)updateCodecPriorities:(NSArray<NSString *> *)codecs;
- (void)notifyNetworkChanged;

- (nullable NSNumber *)makeCallToUri:(NSString *)targetUri
                               isJio:(BOOL)isJio
                        preferredUri:(NSString *)preferredUri
                        hideCallerId:(BOOL)hideCallerId
                               error:(NSError * _Nullable * _Nullable)error;

- (BOOL)answerCall:(int32_t)callId;
- (BOOL)hangupCall:(int32_t)callId statusCode:(NSInteger)statusCode;
- (BOOL)setCall:(int32_t)callId onHold:(BOOL)hold;
- (BOOL)sendDtmf:(NSString *)digits forCall:(int32_t)callId;
- (void)setMicrophoneMuted:(BOOL)muted forCall:(int32_t)callId;
- (void)activateSoundDevice;
- (void)deactivateSoundDevice;

- (NSArray<NSString *> *)availableAudioCodecs;
- (void)shutdown;

@end

NS_ASSUME_NONNULL_END
