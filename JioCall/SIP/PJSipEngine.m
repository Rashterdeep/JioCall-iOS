#import "PJSipEngine.h"

#define PJ_AUTOCONF 1
#import <pjsua-lib/pjsua.h>
#import <pjmedia.h>
#import <AVFoundation/AVFoundation.h>

static PJSipEngine * __weak gSharedEngine = nil;
static pj_bool_t gCollectingSipMsg = PJ_FALSE;
static NSMutableString *gSipMsgBuf = nil;
static NSString *gSipMsgDir = @"SYS";
static NSString *gSipMsgRemote = @"";
static NSLock *gSipLogLock = nil;

static NSError *MakePJSipError(NSString *prefix, pj_status_t status) {
    char errmsg[PJ_ERR_MSG_SIZE];
    pj_strerror(status, errmsg, sizeof(errmsg));
    NSString *msg = [NSString stringWithFormat:@"%@: %s (%d)", prefix, errmsg, (int)status];
    return [NSError errorWithDomain:@"com.rashterdeep.jiocall.pjsip"
                               code:(NSInteger)status
                           userInfo:@{NSLocalizedDescriptionKey: msg}];
}

static NSString *NSStringFromPjStr(const pj_str_t *str) {
    if (!str || !str->ptr || str->slen <= 0) return @"";
    return [[NSString alloc] initWithBytes:str->ptr length:(NSUInteger)str->slen encoding:NSUTF8StringEncoding] ?: @"";
}

static pj_str_t PjStrFromNSString(pj_pool_t *pool, NSString *string) {
    if (!string || string.length == 0) return pj_str("");
    const char *utf8 = string.UTF8String;
    if (!utf8) return pj_str("");
    pj_str_t out;
    pj_strdup2(pool, &out, utf8);
    return out;
}

static NSString *CodecBaseName(NSString *raw) {
    NSString *trimmed = [[raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    NSRange slash = [trimmed rangeOfString:@"/"];
    NSString *name = slash.location != NSNotFound ? [trimmed substringToIndex:slash.location] : trimmed;
    if ([name isEqualToString:@"amr-wb"] || [name isEqualToString:@"amrwb"]) return @"amr-wb";
    if ([name isEqualToString:@"amr"] || [name isEqualToString:@"amr-nb"] || [name isEqualToString:@"amrnb"]) return @"amr";
    return name;
}

static NSString *ActiveCodecForCall(pjsua_call_id callId) {
    pjsua_stream_info si;
    if (pjsua_call_get_stream_info(callId, 0, &si) != PJ_SUCCESS) return @"";
    if (si.type != PJMEDIA_TYPE_AUDIO) return @"";
    const pjmedia_codec_info *fmt = &si.info.aud.fmt;
    NSString *enc = NSStringFromPjStr(&fmt->encoding_name);
    if (enc.length == 0) return @"";
    return [NSString stringWithFormat:@"%@/%u", enc.uppercaseString, fmt->clock_rate];
}

// MARK: - PJSIP Log & Wire Message Capture

static void OnPJSipLog(int level, const char *data, int len) {
    if (!data || len <= 0) return;
    PJSipEngine *engine = gSharedEngine;
    if (!engine || !engine.delegate) return;

    NSString *chunk = [[NSString alloc] initWithBytes:data length:(NSUInteger)len encoding:NSUTF8StringEncoding];
    if (!chunk) return;

    // Parse PJSIP SIP TX/RX blocks delimited by `--begin msg--` / `--end msg--`.
    [gSipLogLock lock];
    NSArray<NSString *> *lines = [chunk componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    NSMutableArray<NSDictionary *> *completed = [NSMutableArray array];

    for (NSString *rawLine in lines) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\r"]];
        NSString *trimmed = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (([trimmed containsString:@"TX "] || [trimmed containsString:@"RX "]) && [trimmed containsString:@" bytes "]) {
            gSipMsgDir = [trimmed containsString:@"TX "] ? @"TX" : @"RX";
            gSipMsgRemote = trimmed;
            gSipMsgBuf = [NSMutableString string];
            gCollectingSipMsg = PJ_TRUE;
        } else if ([trimmed isEqualToString:@"--begin msg--"]) {
            gCollectingSipMsg = PJ_TRUE;
            if (!gSipMsgBuf) gSipMsgBuf = [NSMutableString string];
            else [gSipMsgBuf setString:@""];
        } else if ([trimmed isEqualToString:@"--end msg--"]) {
            if (gCollectingSipMsg) {
                gCollectingSipMsg = PJ_FALSE;
                NSString *packet = [gSipMsgBuf stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                [gSipMsgBuf setString:@""];
                if (packet.length > 0) {
                    NSString *firstLine = [[packet componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]] firstObject] ?: @"";
                    NSString *summary = firstLine.length > 0 ? firstLine : gSipMsgRemote;
                    [completed addObject:@{@"dir": gSipMsgDir ?: @"SYS", @"summary": summary, @"detail": packet}];
                }
            }
        } else if (gCollectingSipMsg) {
            [gSipMsgBuf appendString:line];
            [gSipMsgBuf appendString:@"\n"];
        }
    }
    [gSipLogLock unlock];

    for (NSDictionary *entry in completed) {
        NSString *dir = entry[@"dir"];
        NSString *summary = entry[@"summary"];
        NSString *detail = entry[@"detail"];
        dispatch_async(dispatch_get_main_queue(), ^{
            [engine.delegate sipEngineDidLogMessage:dir summary:summary detail:detail];
        });
    }

    if (level <= 2 && !gCollectingSipMsg) {
        NSString *msg = [chunk stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (msg.length > 0 && ![msg containsString:@"--end msg--"]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [engine.delegate sipEngineDidLogMessage:@"SYS" summary:msg detail:msg];
            });
        }
    }
}

// MARK: - PJSIP Callbacks

static void OnRegState2(pjsua_acc_id acc_id, pjsua_reg_info *info) {
    (void)acc_id;
    PJSipEngine *engine = gSharedEngine;
    if (!engine || !engine.delegate || !info || !info->cbparam) return;

    pj_status_t status = info->cbparam->status;
    int code = info->cbparam->code;
    NSString *reason = NSStringFromPjStr(&info->cbparam->reason);
    int expiration = info->cbparam->expiration;

    PJSipEngineRegState regState = PJSipEngineRegStateUnregistered;
    if (status == PJ_SUCCESS && code >= 200 && code < 300) {
        regState = expiration > 0 ? PJSipEngineRegStateRegistered : PJSipEngineRegStateUnregistered;
    } else if (code >= 300 || status != PJ_SUCCESS) {
        regState = PJSipEngineRegStateFailed;
    } else {
        regState = PJSipEngineRegStateRegistering;
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        [engine.delegate sipEngineDidChangeRegistrationState:regState statusCode:code reason:reason];
    });
}

static void OnIncomingCall(pjsua_acc_id acc_id, pjsua_call_id call_id, pjsip_rx_data *rdata) {
    (void)acc_id;
    (void)rdata;
    PJSipEngine *engine = gSharedEngine;
    if (!engine || !engine.delegate) {
        pjsua_call_hangup(call_id, 486, NULL, NULL);
        return;
    }

    pjsua_call_info ci;
    NSString *remoteUri = @"";
    if (pjsua_call_get_info(call_id, &ci) == PJ_SUCCESS) {
        remoteUri = NSStringFromPjStr(&ci.remote_info);
    }

    // Send 180 Ringing promptly so the caller hears ringback while the UI appears.
    pjsua_call_answer(call_id, 180, NULL, NULL);

    dispatch_async(dispatch_get_main_queue(), ^{
        [engine.delegate sipEngineDidReceiveIncomingCallWithId:(int32_t)call_id remoteUri:remoteUri];
    });
}

static void OnCallState(pjsua_call_id call_id, pjsip_event *e) {
    (void)e;
    PJSipEngine *engine = gSharedEngine;
    if (!engine || !engine.delegate) return;

    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) return;

    PJSipEngineCallState mapped = PJSipEngineCallStateNull;
    switch (ci.state) {
        case PJSIP_INV_STATE_CALLING: mapped = PJSipEngineCallStateCalling; break;
        case PJSIP_INV_STATE_INCOMING: mapped = PJSipEngineCallStateIncoming; break;
        case PJSIP_INV_STATE_EARLY: mapped = PJSipEngineCallStateEarly; break;
        case PJSIP_INV_STATE_CONNECTING: mapped = PJSipEngineCallStateConnecting; break;
        case PJSIP_INV_STATE_CONFIRMED: mapped = PJSipEngineCallStateConfirmed; break;
        case PJSIP_INV_STATE_DISCONNECTED: mapped = PJSipEngineCallStateDisconnected; break;
        default: mapped = PJSipEngineCallStateNull; break;
    }

    NSInteger statusCode = (NSInteger)ci.last_status;
    NSString *reason = NSStringFromPjStr(&ci.last_status_text);
    NSString *codec = ActiveCodecForCall(call_id);

    dispatch_async(dispatch_get_main_queue(), ^{
        [engine.delegate sipEngineDidChangeCallState:(int32_t)call_id
                                               state:mapped
                                          statusCode:statusCode
                                              reason:reason
                                           codecName:codec];
    });
}

static void OnCallMediaState(pjsua_call_id call_id) {
    PJSipEngine *engine = gSharedEngine;
    pjsua_call_info ci;
    if (pjsua_call_get_info(call_id, &ci) != PJ_SUCCESS) return;

    for (unsigned i = 0; i < ci.media_cnt; ++i) {
        if (ci.media[i].type == PJMEDIA_TYPE_AUDIO &&
            (ci.media[i].status == PJSUA_CALL_MEDIA_ACTIVE ||
             ci.media[i].status == PJSUA_CALL_MEDIA_REMOTE_HOLD)) {
            pjsua_conf_port_id slot = ci.media[i].stream.aud.conf_slot;
            if (slot != PJSUA_INVALID_ID) {
                pjsua_conf_connect(slot, 0);
                pjsua_conf_connect(0, slot);
            }
        }
    }

    if (engine && engine.delegate) {
        NSString *codec = ActiveCodecForCall(call_id);
        NSString *reason = NSStringFromPjStr(&ci.last_status_text);
        NSInteger statusCode = (NSInteger)ci.last_status;
        if (codec.length > 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [engine.delegate sipEngineDidChangeCallState:(int32_t)call_id
                                                       state:PJSipEngineCallStateConfirmed
                                                  statusCode:statusCode
                                                      reason:reason
                                                   codecName:codec];
            });
        }
    }
}

// MARK: - Implementation

@implementation PJSipAccountParams
@end

@implementation PJSipEngine {
    BOOL _started;
    pjsua_acc_id _accId;
    pjsua_transport_id _tlsTransportId;
    pjsua_transport_id _tcpTransportId;
    pjsua_transport_id _udpTransportId;
    NSLock *_lock;
    BOOL _threadRegistered;
}

+ (instancetype)shared {
    static PJSipEngine *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[PJSipEngine alloc] init];
        gSharedEngine = instance;
        gSipLogLock = [[NSLock alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _started = NO;
        _accId = PJSUA_INVALID_ID;
        _tlsTransportId = PJSUA_INVALID_ID;
        _tcpTransportId = PJSUA_INVALID_ID;
        _udpTransportId = PJSUA_INVALID_ID;
        _lock = [[NSLock alloc] init];
    }
    return self;
}

- (BOOL)isStarted {
    return _started;
}

- (BOOL)hasAccount {
    return _accId != PJSUA_INVALID_ID;
}

- (void)ensureThreadRegistered {
    if (!pj_thread_is_registered()) {
        static pj_thread_desc desc;
        pj_thread_t *thread = NULL;
        pj_bzero(desc, sizeof(desc));
        pj_thread_register("ios-swift", desc, &thread);
    }
}

- (BOOL)startWithUserAgent:(NSString *)userAgent
           preferredCodecs:(NSArray<NSString *> *)codecs
          echoCancellation:(BOOL)echoCancellation
                     error:(NSError * _Nullable * _Nullable)error {
    [_lock lock];
    if (_started) {
        [_lock unlock];
        [self updateCodecPriorities:codecs];
        return YES;
    }

    pj_status_t status = pjsua_create();
    if (status != PJ_SUCCESS) {
        [_lock unlock];
        if (error) *error = MakePJSipError(@"pjsua_create failed", status);
        return NO;
    }

    pjsua_config uaCfg;
    pjsua_config_default(&uaCfg);
    uaCfg.max_calls = 4;
    uaCfg.cb.on_reg_state2 = &OnRegState2;
    uaCfg.cb.on_incoming_call = &OnIncomingCall;
    uaCfg.cb.on_call_state = &OnCallState;
    uaCfg.cb.on_call_media_state = &OnCallMediaState;
    uaCfg.user_agent = pj_str((char *)(userAgent.length > 0 ? userAgent.UTF8String : "JUICEJFV-1.3.32"));

    pjsua_logging_config logCfg;
    pjsua_logging_config_default(&logCfg);
    logCfg.level = 4;
    logCfg.console_level = 3;
    logCfg.msg_logging = PJ_TRUE;
    logCfg.cb = &OnPJSipLog;

    pjsua_media_config mediaCfg;
    pjsua_media_config_default(&mediaCfg);
    mediaCfg.clock_rate = 16000;
    mediaCfg.snd_clock_rate = 16000;
    mediaCfg.ec_tail_len = echoCancellation ? 120 : 0;
    mediaCfg.no_vad = PJ_TRUE;
    mediaCfg.enable_ice = PJ_FALSE;
    mediaCfg.snd_auto_close_time = 1;

    status = pjsua_init(&uaCfg, &logCfg, &mediaCfg);
    if (status != PJ_SUCCESS) {
        pjsua_destroy();
        [_lock unlock];
        if (error) *error = MakePJSipError(@"pjsua_init failed", status);
        return NO;
    }

    // Create TLS transport (accept self-signed cert for local JioFiber/AirFiber ONT :5068).
    pjsua_transport_config tlsCfg;
    pjsua_transport_config_default(&tlsCfg);
    tlsCfg.port = 0;
    tlsCfg.tls_setting.verify_server = PJ_FALSE;
    tlsCfg.tls_setting.verify_client = PJ_FALSE;
    tlsCfg.tls_setting.method = PJSIP_SSL_UNSPECIFIED_METHOD;
    status = pjsua_transport_create(PJSIP_TRANSPORT_TLS, &tlsCfg, &_tlsTransportId);
    if (status != PJ_SUCCESS) {
        NSLog(@"[JioCall] TLS transport warning: %d", status);
        _tlsTransportId = PJSUA_INVALID_ID;
    }

    pjsua_transport_config tcpCfg;
    pjsua_transport_config_default(&tcpCfg);
    tcpCfg.port = 0;
    if (pjsua_transport_create(PJSIP_TRANSPORT_TCP, &tcpCfg, &_tcpTransportId) != PJ_SUCCESS) {
        _tcpTransportId = PJSUA_INVALID_ID;
    }

    pjsua_transport_config udpCfg;
    pjsua_transport_config_default(&udpCfg);
    udpCfg.port = 0;
    if (pjsua_transport_create(PJSIP_TRANSPORT_UDP, &udpCfg, &_udpTransportId) != PJ_SUCCESS) {
        _udpTransportId = PJSUA_INVALID_ID;
    }

    // Let CallKit / active call manage audio hardware instead of holding mic while idle.
    pjsua_set_no_snd_dev();

    status = pjsua_start();
    if (status != PJ_SUCCESS) {
        pjsua_destroy();
        [_lock unlock];
        if (error) *error = MakePJSipError(@"pjsua_start failed", status);
        return NO;
    }

    _started = YES;
    [_lock unlock];

    [self updateCodecPriorities:codecs];

    NSArray<NSString *> *available = [self availableAudioCodecs];
    NSString *codecSummary = [NSString stringWithFormat:@"PJSIP started (TLS=%d, codecs=%@)",
                              (int)_tlsTransportId, [available componentsJoinedByString:@", "]];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate sipEngineDidLogMessage:@"SYS" summary:codecSummary detail:codecSummary];
    });
    return YES;
}

- (void)updateCodecPriorities:(NSArray<NSString *> *)codecs {
    if (!_started) return;
    [self ensureThreadRegistered];

    pjsua_codec_info info[64];
    unsigned count = 64;
    if (pjsua_enum_codecs(info, &count) != PJ_SUCCESS) return;

    NSMutableArray<NSString *> *desired = [NSMutableArray array];
    for (NSString *raw in codecs) {
        NSString *base = CodecBaseName(raw);
        if (base.length > 0 && ![desired containsObject:base]) {
            [desired addObject:base];
        }
    }

    for (unsigned i = 0; i < count; ++i) {
        NSString *codecId = NSStringFromPjStr(&info[i].codec_id);
        NSString *base = CodecBaseName(codecId);
        NSUInteger idx = [desired indexOfObject:base];
        pj_uint8_t priority = 10;
        if (idx != NSNotFound) {
            priority = (pj_uint8_t)MAX(150, 250 - (int)idx * 10);
        }
        pjsua_codec_set_priority(&info[i].codec_id, priority);

        // Configure AMR-NB and AMR-WB octet-aligned mode matching Jio IMS expectations.
        if ([base isEqualToString:@"amr-wb"] || [base isEqualToString:@"amr"]) {
            pjmedia_codec_param param;
            if (pjsua_codec_get_param(&info[i].codec_id, &param) == PJ_SUCCESS) {
                BOOL isWB = [base isEqualToString:@"amr-wb"];
                pj_uint32_t bps = isWB ? 23850 : 12200;
                param.info.avg_bps = bps;
                param.info.max_bps = bps;
                param.setting.vad = 0;
                param.setting.cng = 0;
                param.setting.plc = 1;

                param.setting.enc_fmtp.cnt = 0;
                param.setting.dec_fmtp.cnt = 0;

                param.setting.enc_fmtp.param[param.setting.enc_fmtp.cnt].name = pj_str("octet-align");
                param.setting.enc_fmtp.param[param.setting.enc_fmtp.cnt].val = pj_str("1");
                param.setting.enc_fmtp.cnt++;

                param.setting.enc_fmtp.param[param.setting.enc_fmtp.cnt].name = pj_str("mode-change-capability");
                param.setting.enc_fmtp.param[param.setting.enc_fmtp.cnt].val = pj_str("2");
                param.setting.enc_fmtp.cnt++;

                param.setting.enc_fmtp.param[param.setting.enc_fmtp.cnt].name = pj_str("max-red");
                param.setting.enc_fmtp.param[param.setting.enc_fmtp.cnt].val = pj_str("0");
                param.setting.enc_fmtp.cnt++;

                param.setting.dec_fmtp.param[param.setting.dec_fmtp.cnt].name = pj_str("octet-align");
                param.setting.dec_fmtp.param[param.setting.dec_fmtp.cnt].val = pj_str("1");
                param.setting.dec_fmtp.cnt++;

                if (!isWB) {
                    param.setting.enc_fmtp.param[param.setting.enc_fmtp.cnt].name = pj_str("mode-set");
                    param.setting.enc_fmtp.param[param.setting.enc_fmtp.cnt].val = pj_str("0,1,2,3,4,5,6,7");
                    param.setting.enc_fmtp.cnt++;

                    param.setting.dec_fmtp.param[param.setting.dec_fmtp.cnt].name = pj_str("mode-set");
                    param.setting.dec_fmtp.param[param.setting.dec_fmtp.cnt].val = pj_str("0,1,2,3,4,5,6,7");
                    param.setting.dec_fmtp.cnt++;
                }

                pjsua_codec_set_param(&info[i].codec_id, &param);
            }
        }
    }
}

- (NSArray<NSString *> *)availableAudioCodecs {
    if (!_started) return @[];
    [self ensureThreadRegistered];
    pjsua_codec_info info[64];
    unsigned count = 64;
    if (pjsua_enum_codecs(info, &count) != PJ_SUCCESS) return @[];
    NSMutableArray<NSString *> *list = [NSMutableArray arrayWithCapacity:count];
    for (unsigned i = 0; i < count; ++i) {
        [list addObject:[NSString stringWithFormat:@"%@(%u)", NSStringFromPjStr(&info[i].codec_id), info[i].priority]];
    }
    return list;
}

- (BOOL)registerAccount:(PJSipAccountParams *)params
                  error:(NSError * _Nullable * _Nullable)error {
    if (!_started) {
        if (error) *error = MakePJSipError(@"PJSIP not started", PJ_EINVALIDOP);
        return NO;
    }
    [self ensureThreadRegistered];

    [_lock lock];
    if (_accId != PJSUA_INVALID_ID) {
        pjsua_acc_del(_accId);
        _accId = PJSUA_INVALID_ID;
    }

    pj_pool_t *pool = pjsua_pool_create("jiocall_acc", 4096, 1024);
    if (!pool) {
        [_lock unlock];
        if (error) *error = MakePJSipError(@"Failed to allocate pool", PJ_ENOMEM);
        return NO;
    }

    pjsua_acc_config cfg;
    pjsua_acc_config_default(&cfg);

    cfg.id = PjStrFromNSString(pool, params.idUri);
    cfg.reg_uri = PjStrFromNSString(pool, params.registrarUri);
    cfg.register_on_acc_add = PJ_TRUE;
    unsigned timeoutSec = (unsigned)MAX(60, MIN(3600, params.registerRefreshSec));
    if (params.isJio) timeoutSec = MIN(timeoutSec, 300);
    cfg.reg_timeout = timeoutSec;
    cfg.reg_delay_before_refresh = 30;
    cfg.ka_interval = (unsigned)MAX(0, MIN(300, params.keepAliveSec));

    if (params.proxyUri.length > 0) {
        cfg.proxy_cnt = 1;
        cfg.proxy[0] = PjStrFromNSString(pool, params.proxyUri);
    }

    NSString *tr = params.transport.lowercaseString;
    if ([tr isEqualToString:@"tls"] && _tlsTransportId != PJSUA_INVALID_ID) {
        cfg.transport_id = _tlsTransportId;
    } else if ([tr isEqualToString:@"tcp"] && _tcpTransportId != PJSUA_INVALID_ID) {
        cfg.transport_id = _tcpTransportId;
    } else if ([tr isEqualToString:@"udp"] && _udpTransportId != PJSUA_INVALID_ID) {
        cfg.transport_id = _udpTransportId;
    }

    cfg.cred_count = 1;
    cfg.cred_info[0].realm = PjStrFromNSString(pool, params.realm.length > 0 ? params.realm : @"*");
    cfg.cred_info[0].scheme = pj_str("Digest");
    cfg.cred_info[0].username = PjStrFromNSString(pool, params.username);
    cfg.cred_info[0].data_type = PJSIP_CRED_DATA_PLAIN_PASSWD;
    cfg.cred_info[0].data = PjStrFromNSString(pool, params.password);

    cfg.require_100rel = PJSUA_100REL_OPTIONAL;
    cfg.use_timer = PJSUA_SIP_TIMER_OPTIONAL;
    cfg.timer_setting.min_se = 90;
    cfg.timer_setting.sess_expires = 1800;

    // Match JioCall Android / RusTone NAT settings: keep Via/Contact/SDP untouched on Jio ONT.
    cfg.allow_via_rewrite = PJ_FALSE;
    cfg.allow_contact_rewrite = PJ_FALSE;
    cfg.allow_sdp_nat_rewrite = PJ_FALSE;
    cfg.sip_stun_use = PJSUA_STUN_USE_DISABLED;
    cfg.media_stun_use = PJSUA_STUN_USE_DISABLED;

    // RTP port range outside ephemeral ports (4000-4200).
    cfg.rtp_cfg.port = 4000;
    cfg.rtp_cfg.port_range = 200;

    if (params.isJio) {
        cfg.use_rfc5626 = 1;
        NSString *inst = [NSString stringWithFormat:@"<%@>", params.instanceId];
        cfg.rfc5626_instance_id = PjStrFromNSString(pool, inst);

        cfg.contact_params = PjStrFromNSString(
            pool,
            @";+u.jio.jfv;+g.3gpp.icsi-ref=\"urn%3Aurn-7%3A3gpp-service.ims.icsi.mmtel\";+g.gsma.rcs.telephony=\"none\";video"
        );

        pjsip_generic_string_hdr *pani = PJ_POOL_ALLOC_T(pool, pjsip_generic_string_hdr);
        pj_str_t hName1 = pj_str("P-Access-Network-Info");
        pj_str_t hVal1 = pj_str("IEEE-802.11");
        pjsip_generic_string_hdr_init2(pani, &hName1, &hVal1);
        pj_list_push_back(&cfg.reg_hdr_list, pani);

        pjsip_generic_string_hdr *ppi = PJ_POOL_ALLOC_T(pool, pjsip_generic_string_hdr);
        pj_str_t hName2 = pj_str("P-Preferred-Identity");
        pj_str_t hVal2 = PjStrFromNSString(pool, params.idUri);
        pjsip_generic_string_hdr_init2(ppi, &hName2, &hVal2);
        pj_list_push_back(&cfg.reg_hdr_list, ppi);
    }

    pjsua_acc_id newAccId = PJSUA_INVALID_ID;
    pj_status_t status = pjsua_acc_add(&cfg, PJ_TRUE, &newAccId);
    pj_pool_release(pool);

    if (status != PJ_SUCCESS) {
        [_lock unlock];
        if (error) *error = MakePJSipError(@"pjsua_acc_add failed", status);
        return NO;
    }

    _accId = newAccId;
    [_lock unlock];
    return YES;
}

- (void)unregisterAccount {
    [_lock lock];
    if (_started && _accId != PJSUA_INVALID_ID) {
        [self ensureThreadRegistered];
        pjsua_acc_set_registration(_accId, PJ_FALSE);
        pjsua_acc_del(_accId);
        _accId = PJSUA_INVALID_ID;
    }
    [_lock unlock];
}

- (void)refreshRegistration {
    if (!_started || _accId == PJSUA_INVALID_ID) return;
    [self ensureThreadRegistered];
    pjsua_acc_set_registration(_accId, PJ_TRUE);
}

- (void)notifyNetworkChanged {
    if (!_started) return;
    [self ensureThreadRegistered];
    pjsua_ip_change_param param;
    pjsua_ip_change_param_default(&param);
    param.restart_listener = PJ_TRUE;
    param.restart_lis_delay = 100;
    pjsua_handle_ip_change(&param);
}

- (nullable NSNumber *)makeCallToUri:(NSString *)targetUri
                               isJio:(BOOL)isJio
                        preferredUri:(NSString *)preferredUri
                        hideCallerId:(BOOL)hideCallerId
                               error:(NSError * _Nullable * _Nullable)error {
    if (!_started || _accId == PJSUA_INVALID_ID) {
        if (error) *error = MakePJSipError(@"Not registered", PJ_EINVALIDOP);
        return nil;
    }
    [self ensureThreadRegistered];

    pj_pool_t *pool = pjsua_pool_create("jiocall_inv", 2048, 512);
    pj_str_t dst = PjStrFromNSString(pool, targetUri);

    pjsua_call_setting opt;
    pjsua_call_setting_default(&opt);
    opt.aud_cnt = 1;
    opt.vid_cnt = 0;

    pjsua_msg_data msgData;
    pjsua_msg_data_init(&msgData);

    if (isJio) {
        pjsip_generic_string_hdr *pani = PJ_POOL_ALLOC_T(pool, pjsip_generic_string_hdr);
        pj_str_t n1 = pj_str("P-Access-Network-Info");
        pj_str_t v1 = pj_str("IEEE-802.11");
        pjsip_generic_string_hdr_init2(pani, &n1, &v1);
        pj_list_push_back(&msgData.hdr_list, pani);

        if (!hideCallerId && preferredUri.length > 0) {
            pjsip_generic_string_hdr *ppi = PJ_POOL_ALLOC_T(pool, pjsip_generic_string_hdr);
            pj_str_t n2 = pj_str("P-Preferred-Identity");
            pj_str_t v2 = PjStrFromNSString(pool, preferredUri);
            pjsip_generic_string_hdr_init2(ppi, &n2, &v2);
            pj_list_push_back(&msgData.hdr_list, ppi);
        }
    }

    if (hideCallerId) {
        pjsip_generic_string_hdr *privacy = PJ_POOL_ALLOC_T(pool, pjsip_generic_string_hdr);
        pj_str_t n = pj_str("Privacy");
        pj_str_t v = pj_str("id");
        pjsip_generic_string_hdr_init2(privacy, &n, &v);
        pj_list_push_back(&msgData.hdr_list, privacy);
    }

    pjsua_call_id callId = PJSUA_INVALID_ID;
    pj_status_t status = pjsua_call_make_call(_accId, &dst, &opt, NULL, &msgData, &callId);
    pj_pool_release(pool);

    if (status != PJ_SUCCESS) {
        if (error) *error = MakePJSipError(@"Call failed", status);
        return nil;
    }
    return @((int32_t)callId);
}

- (BOOL)answerCall:(int32_t)callId {
    if (!_started || callId < 0) return NO;
    [self ensureThreadRegistered];
    pjsua_call_setting opt;
    pjsua_call_setting_default(&opt);
    opt.aud_cnt = 1;
    opt.vid_cnt = 0;
    return pjsua_call_answer2(callId, &opt, 200, NULL, NULL) == PJ_SUCCESS;
}

- (BOOL)hangupCall:(int32_t)callId statusCode:(NSInteger)statusCode {
    if (!_started || callId < 0) return NO;
    [self ensureThreadRegistered];
    unsigned code = statusCode > 0 ? (unsigned)statusCode : 0;
    return pjsua_call_hangup(callId, code, NULL, NULL) == PJ_SUCCESS;
}

- (BOOL)setCall:(int32_t)callId onHold:(BOOL)hold {
    if (!_started || callId < 0) return NO;
    [self ensureThreadRegistered];
    if (hold) {
        return pjsua_call_set_hold(callId, NULL) == PJ_SUCCESS;
    } else {
        pjsua_call_setting opt;
        pjsua_call_setting_default(&opt);
        opt.aud_cnt = 1;
        opt.vid_cnt = 0;
        opt.flag = PJSUA_CALL_UNHOLD;
        return pjsua_call_reinvite2(callId, &opt, NULL) == PJ_SUCCESS;
    }
}

- (BOOL)sendDtmf:(NSString *)digits forCall:(int32_t)callId {
    if (!_started || callId < 0 || digits.length == 0) return NO;
    [self ensureThreadRegistered];
    pj_str_t pjDigits = pj_str((char *)digits.UTF8String);
    return pjsua_call_dial_dtmf(callId, &pjDigits) == PJ_SUCCESS;
}

- (void)setMicrophoneMuted:(BOOL)muted forCall:(int32_t)callId {
    if (!_started || callId < 0) return;
    [self ensureThreadRegistered];
    pjsua_call_info ci;
    if (pjsua_call_get_info(callId, &ci) != PJ_SUCCESS) return;
    if (ci.conf_slot == PJSUA_INVALID_ID) return;
    if (muted) {
        pjsua_conf_disconnect(0, ci.conf_slot);
    } else {
        pjsua_conf_connect(0, ci.conf_slot);
    }
}

- (void)activateSoundDevice {
    if (!_started) return;
    [self ensureThreadRegistered];
    pjsua_set_snd_dev(PJMEDIA_AUD_DEFAULT_CAPTURE_DEV, PJMEDIA_AUD_DEFAULT_PLAYBACK_DEV);
}

- (void)deactivateSoundDevice {
    if (!_started) return;
    [self ensureThreadRegistered];
    pjsua_set_no_snd_dev();
}

- (void)shutdown {
    [_lock lock];
    if (_started) {
        [self ensureThreadRegistered];
        pjsua_destroy();
        _started = NO;
        _accId = PJSUA_INVALID_ID;
        _tlsTransportId = PJSUA_INVALID_ID;
        _tcpTransportId = PJSUA_INVALID_ID;
        _udpTransportId = PJSUA_INVALID_ID;
    }
    [_lock unlock];
}

@end
