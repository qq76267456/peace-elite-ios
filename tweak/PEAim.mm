// PEAim.mm - 自瞄数学与输出线程。
#import "PEAim.h"
#import "PEHID.h"
#import "PECompat.h"

#import <CoreMotion/CoreMotion.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>

// ============================================================================
// 一、so_touch 数值核心：与 jni/aimbot/so_touch_math.h 逐行对应。
// ============================================================================
namespace so_touch {

struct CameraBase { float depth = 0, right = 0, up = 0, vertical_error = 0, horizontal_error = 0; };

inline void camera_sincos(float angle, float &sine, float &cosine)
{
    sine = std::sin(angle);
    cosine = std::cos(angle);
}

inline CameraBase camera_base_from_delta(float dx, float dy, float dz, float pitch, float yaw, float roll)
{
    constexpr float radians = 0.01745329238474369f;
    constexpr float degrees = 57.2957763671875f;
    float sp, cp, sy, cy, sr, cr;
    camera_sincos(pitch * radians, sp, cp);
    camera_sincos(yaw * radians, sy, cy);
    camera_sincos(roll * radians, sr, cr);
    const float a = sp * sr, b = sp * cr;
    const float forward_x = cp * cy, forward_y = cp * sy;
    const float right_x = std::fma(a, cy, -(sy * cr));
    const float right_y = std::fma(a, sy, cy * cr);
    const float right_z = -(sr * cp);
    const float up_x = -std::fma(b, cy, sy * sr);
    const float up_y = std::fma(cy, sr, -(sy * b));
    const float up_z = cp * cr;
    CameraBase out;
    out.depth = std::fma(dz, sp, std::fma(dx, forward_x, dy * forward_y));
    out.right = std::fma(dz, right_z, std::fma(dx, right_x, dy * right_y));
    out.up = std::fma(dz, up_z, std::fma(dx, up_x, dy * up_y));
    if (out.depth >= 1.f) {
        out.vertical_error = std::atan2(out.up, out.depth) * degrees;
        out.horizontal_error = std::atan2(out.right, out.depth) * degrees;
    }
    return out;
}

struct Config {
    int32_t strength = 50;
    int32_t recoil = 30;
    bool invert_first = false;
    bool invert_second = false;
};

struct Frame {
    float projected_x = 0, projected_y = 0;
    float horizontal_error = 0;
    float dt_seconds = .008f;
    uint64_t now_ms = 0;
    int32_t screen_width = 0, screen_height = 0;
    bool firing = false;
    bool projection_valid = true;
    bool within_camera_fov = true;
};

struct State {
    float recoil_gain = 0;
    float previous_abs_horizontal = -1;
    float stall_reference = 0;
    int32_t stall_count = 0;
    uint64_t cooldown_until_ms = 0;
    uint64_t previous_iteration_ms = 0;
};

struct Output {
    float move_x = 0, move_y = 0, anchor_x = 0, anchor_y = 0;
    bool blocked = false, release = false, has_motion = false;
};

inline void reset_observation(State &state)
{
    state.previous_abs_horizontal = -1;
    state.stall_count = 0;
}

inline void reset_control(State &state)
{
    const uint64_t cooldown = state.cooldown_until_ms;
    state = State{};
    state.cooldown_until_ms = cooldown;
}

inline void reset_all(State &state) { state = State{}; }

inline float timestep_seconds(const State &state, uint64_t now_ms)
{
    if (state.previous_iteration_ms < 1) return .008f;
    const int64_t elapsed = static_cast<int64_t>(now_ms - state.previous_iteration_ms);
    return std::clamp(static_cast<float>(elapsed) / 1000.f, .001f, .04f);
}

inline bool within_camera_fov(float horizontal_error, float vertical_error, float field_of_view,
                              float aspect, bool vertical_fov, int32_t width, int32_t height)
{
    constexpr float radians = 0.01745329238474369f;
    constexpr float degrees = 57.2957763671875f;
    const float half = field_of_view * .5f;
    const float tangent = std::tan(half * radians);
    float horizontal = half;
    float vertical = half;
    if (vertical_fov) {
        if (!(aspect > 0))
            aspect = (float)std::max(width, 1) / (float)std::max(height, 1);
        horizontal = std::atan(tangent * aspect) * degrees;
    } else if (aspect > 0) {
        const float scaled_half_height = aspect * ((float)std::max(height, 1) * .5f);
        horizontal = std::atan(tangent * (((float)width * .5f) / scaled_half_height)) * degrees;
        vertical = std::atan(tangent * (((float)height * .5f) / scaled_half_height)) * degrees;
    } else {
        vertical = std::atan(tangent * ((float)height / (float)std::max(width, 1))) * degrees;
    }
    return std::fabs(horizontal_error) <= horizontal + 8.f &&
           std::fabs(vertical_error) <= vertical + 8.f;
}

inline Output step(State &state, const Config &config, const Frame &frame)
{
    Output out;
    out.anchor_x = (float)frame.screen_width * .6f;
    out.anchor_y = (float)frame.screen_height * .5f;
    state.previous_iteration_ms = frame.now_ms;
    if (frame.now_ms < state.cooldown_until_ms || !frame.projection_valid ||
        !frame.within_camera_fov || frame.screen_width < 1 || frame.screen_height < 1) {
        reset_observation(state);
        out.blocked = out.release = true;
        return out;
    }
    float desired = std::clamp((float)config.recoil / 100.f, 0.f, 1.f);
    if (!frame.firing) desired = 0;
    const float response = 1.f - std::exp(frame.dt_seconds * -45.f);
    float gain = std::fma(desired - state.recoil_gain, response, state.recoil_gain);
    if (!frame.firing && gain < .0001f) gain = 0;
    state.recoil_gain = gain;

    const float width = (float)frame.screen_width;
    const float height = (float)frame.screen_height;
    const float target_x = config.invert_first ? width - frame.projected_x : frame.projected_x;
    const float target_y = config.invert_second ? height - frame.projected_y : frame.projected_y;
    const float absolute = std::fabs(frame.horizontal_error);

    if (state.previous_abs_horizontal < 0 ||
        absolute <= state.previous_abs_horizontal + .05f ||
        std::fabs(std::fma(width, -.5f, target_x)) <= 40.f) {
        state.stall_count = 0;
    } else if (state.stall_count == 0) {
        state.stall_reference = state.previous_abs_horizontal;
        state.stall_count = 1;
    } else {
        const int32_t previous_count = state.stall_count;
        ++state.stall_count;
        if (previous_count >= 5 && absolute - state.stall_reference >= 3.f) {
            state.cooldown_until_ms = frame.now_ms + 400;
            reset_observation(state);
            out.blocked = out.release = true;
            return out;
        }
    }

    const float normalized = std::clamp((float)config.strength / 100.f, .01f, 1.f);
    const float divisor = std::fma(normalized, -70.f, 80.f);
    float dx = std::clamp((target_x - width * .5f) / divisor, -60.f, 60.f);
    float dy = std::clamp((target_y - height * .5f) / divisor, -60.f, 60.f);
    if (std::fabs(dx) < .2f) dx = 0;
    if (std::fabs(dy) < .2f) dy = 0;
    out.move_x = dx;
    out.move_y = dy + (config.invert_second ? -(gain * 4.f) : gain * 4.f);
    out.has_motion = out.move_x != 0 || out.move_y != 0;
    state.previous_abs_horizontal = absolute;
    return out;
}

struct Session { float x = 0, y = 0; bool active = false; };
struct SessionPlan {
    bool up = false, down = false, move = false;
    int32_t down_x = 0, down_y = 0, move_x = 0, move_y = 0;
};

inline int32_t rounded_coordinate(float value) { return (int32_t)std::round(value); }

inline void release_session(Session &session, float anchor_x, float anchor_y)
{
    session.active = false;
    session.x = anchor_x;
    session.y = anchor_y;
}

inline SessionPlan plan_session(Session &session, const Output &out)
{
    SessionPlan plan;
    if (out.release) {
        plan.up = session.active;
        release_session(session, out.anchor_x, out.anchor_y);
        return plan;
    }
    if (!out.has_motion) return plan;
    if (session.active && (std::fabs(session.x - out.anchor_x) > 250.f ||
                           std::fabs(session.y - out.anchor_y) > 250.f)) {
        plan.up = true;
        release_session(session, out.anchor_x, out.anchor_y);
    }
    if (!session.active) {
        session.x = out.anchor_x;
        session.y = out.anchor_y;
        session.active = true;
        plan.down = true;
        plan.down_x = rounded_coordinate(session.x);
        plan.down_y = rounded_coordinate(session.y);
    }
    session.x += out.move_x;
    session.y += out.move_y;
    plan.move = true;
    plan.move_x = rounded_coordinate(session.x);
    plan.move_y = rounded_coordinate(session.y);
    return plan;
}

} // namespace so_touch

// ============================================================================
// 二、aim_curve 轨迹：与 jni/aimbot/aim_curve.h 逐行对应。
// ============================================================================
namespace aim_curve {

struct Point { float x = 0.f, y = 0.f; };
struct Settings {
    bool enabled = false;
    bool randomStart = false;
    int durationMs = 450;
    Point control1{.25f, -.2f};
    Point control2{.75f, .2f};
};

inline void Sanitize(Settings &settings)
{
    const Settings defaults{};
    settings.durationMs = std::clamp(settings.durationMs, 100, 2000);
    const auto finiteClamp = [](float value, float low, float high, float fallback) {
        return std::isfinite(value) ? std::clamp(value, low, high) : fallback;
    };
    settings.control1.x = finiteClamp(settings.control1.x, 0.f, 1.f, defaults.control1.x);
    settings.control1.y = finiteClamp(settings.control1.y, -.75f, .75f, defaults.control1.y);
    settings.control2.x = finiteClamp(settings.control2.x, 0.f, 1.f, defaults.control2.x);
    settings.control2.y = finiteClamp(settings.control2.y, -.75f, .75f, defaults.control2.y);
}

inline Point Evaluate(const Settings &settings, float t)
{
    t = std::clamp(t, 0.f, 1.f);
    const float u = 1.f - t;
    return {3.f * u * u * t * settings.control1.x + 3.f * u * t * t * settings.control2.x + t * t * t,
            3.f * u * u * t * settings.control1.y + 3.f * u * t * t * settings.control2.y};
}

struct State {
    bool active = false;
    uint64_t actor = 0, startedAtMs = 0, random = 0;
    float startT = 0.f;
    Point initialError{};
    Settings settings{};
};

inline void Reset(State &state) { state.active = false; }

inline Point Step(State &state, Settings settings, uint64_t actor, uint64_t nowMs,
                  float errorX, float errorY)
{
    Sanitize(settings);
    if (!settings.enabled || !actor || !std::isfinite(errorX) || !std::isfinite(errorY)) {
        Reset(state);
        return {errorX, errorY};
    }
    if (!state.active || state.actor != actor || nowMs < state.startedAtMs ||
        state.settings.durationMs != settings.durationMs ||
        state.settings.randomStart != settings.randomStart ||
        state.settings.control1.x != settings.control1.x ||
        state.settings.control1.y != settings.control1.y ||
        state.settings.control2.x != settings.control2.x ||
        state.settings.control2.y != settings.control2.y) {
        state.active = true;
        state.actor = actor;
        state.startedAtMs = nowMs;
        state.settings = settings;
        state.initialError = {errorX, errorY};
        state.startT = 0.f;
        if (settings.randomStart) {
            if (!state.random) state.random = (nowMs ^ actor ^ UINT64_C(0x9e3779b97f4a7c15)) | 1;
            state.random ^= state.random << 13;
            state.random ^= state.random >> 7;
            state.random ^= state.random << 17;
            state.startT = (float)(state.random >> 40) / 16777216.f * .65f;
        }
    }
    const uint64_t elapsed = nowMs - state.startedAtMs;
    if (elapsed >= (uint64_t)settings.durationMs) return {errorX, errorY};
    const float progress = (float)elapsed / (float)settings.durationMs;
    const Point start = Evaluate(settings, state.startT);
    const Point point = Evaluate(settings, state.startT + (1.f - state.startT) * progress);
    const float endX = 1.f - start.x, endY = -start.y;
    const float denominator = endX * endX + endY * endY;
    if (denominator < .000001f) return {errorX, errorY};
    const float dx = point.x - start.x, dy = point.y - start.y;
    const float x = (dx * endX + dy * endY) / denominator;
    const float y = (dy * endX - dx * endY) / denominator;
    return {errorX + (x - 1.f) * state.initialError.x - y * state.initialError.y,
            errorY + (x - 1.f) * state.initialError.y + y * state.initialError.x};
}

} // namespace aim_curve

// ============================================================================
// 三、控制器：目标选择 + 输出 + 扳机 + 追踪 + 陀螺仪读取。
// ============================================================================
namespace {

constexpr int kTouchSlot = 9;      // 与 Android Syscall 后端 slot 9 对齐
constexpr int kTriggerSlot = 10;
constexpr int kGyroSlot = 8;
constexpr uint64_t kNoTarget = 0;

struct Target {
    uint64_t actor = 0;
    PEVec3 point{};
    PEVec3 origin{};
    float meters = 0.f;
    float pixelDistance = 1e9f;
    float horizontalError = 0.f;
    float verticalError = 0.f;
    bool valid = false;
    bool downed = false;
    bool bot = false;
};

PEVec3 BoneOrFallback(const PEActor &actor, int aimBone, float meters)
{
    if (actor.bonesValid) {
        switch (aimBone) {
            case 0: return actor.bones[0];              // 头
            case 1: return actor.bones[2];              // 胸（spine_03）
            case 2: return actor.bones[5];              // 腰（pelvis）
            case 3: {                                   // 自适应：优先头，远距离用胸
                if (meters < 60.f) return actor.bones[0];
                return actor.bones[2];
            }
            default: return actor.bones[0];
        }
    }
    // 骨骼不可读时用胶囊体估算：头顶在位置点上方一个半高。
    const float half = actor.capsuleValid ? actor.capsuleHalfHeight : 90.f;
    PEVec3 point = actor.location;
    point.z += aimBone == 0 ? half * .92f : aimBone == 1 ? half * .35f : 0.f;
    return point;
}

float AngularRadiusForPixels(const PECamera &camera, CGSize size, float pixels)
{
    if (!camera.valid || size.width < 2) return 180.f;
    const float halfFov = camera.fov * .5f * 3.14159265358979323846f / 180.f;
    const float focal = (float)size.width * .5f / std::tan(halfFov);
    return std::atan(std::max(pixels, 1.f) / std::max(focal, 1.f)) * 180.f / 3.14159265358979323846f;
}

inline float ClampF(float value, float low, float high, float fallback)
{
    return std::isfinite(value) ? std::clamp(value, low, high) : fallback;
}

} // namespace

@implementation PEAimController {
    so_touch::State _soState;
    so_touch::Session _session;
    so_touch::Config _soConfig;
    aim_curve::State _curveState;
    CMMotionManager *_motion;
    uint64_t _lastUpdateMs;
    uint64_t _lastTargetActor;
    uint64_t _triggerDownAtMs;
    uint64_t _triggerSinceMs;
    uint64_t _lastBunnyHopMs;
    uint64_t _lastAutoFlashMs;
    int _triggerPhase;
    CGSize _viewport;
    BOOL _touchActive;
    uint64_t _trackRollActor;
    BOOL _trackRollAllowed;
    uint32_t _trackRandom;
}

@synthesize lockedActor = _lockedActor;
@synthesize lockedScreenPoint = _lockedScreenPoint;
@synthesize touchAiming = _touchAiming;
@synthesize gyroActive = _gyroActive;
@synthesize triggerHolding = _triggerHolding;
@synthesize adaptiveStrength = _adaptiveStrength;
@synthesize lastErrorCode = _lastErrorCode;

+ (instancetype)shared
{
    static PEAimController *controller = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ controller = [PEAimController new]; });
    return controller;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _adaptiveStrength = 50.f;
        _motion = [CMMotionManager new];
        if (_motion.deviceMotionAvailable)
            [_motion startDeviceMotionUpdatesUsingReferenceFrame:CMAttitudeReferenceFrameXArbitraryZVertical];
    }
    return self;
}

- (void)releaseAll
{
    PEHIDTouchUp(kTouchSlot, (int)(_viewport.width * .6f), (int)(_viewport.height * .5f),
                 (int)_viewport.width, (int)_viewport.height);
    PEHIDTouchUp(kTriggerSlot, (int)(_viewport.width * .5f), (int)(_viewport.height * .5f),
                 (int)_viewport.width, (int)_viewport.height);
    PEHIDTouchUp(kGyroSlot, (int)(_viewport.width * .5f), (int)(_viewport.height * .5f),
                 (int)_viewport.width, (int)_viewport.height);
    _session.active = false;
    _touchActive = NO;
    _triggerHolding = NO;
    _triggerPhase = 0;
    so_touch::reset_all(_soState);
    aim_curve::Reset(_curveState);
}

- (void)dealloc
{
    [_motion stopDeviceMotionUpdates];
}

- (Target)chooseTarget:(const PEFrame *)frame config:(PEConfig *)config aimBone:(int)aimBone
               priority:(int)priority ignoreBot:(BOOL)ignoreBot fovPixels:(float)fovPixels
{
    Target best{};
    const CGSize size = _viewport;
    const CGPoint crosshair = CGPointMake(size.width * .5f, size.height * .5f);
    const float fovLimit = std::max(fovPixels, 1.f);
    const float maxMeters = 900.f;
    for (int i = 0; i < frame->actorCount; ++i) {
        const PEActor &actor = frame->actors[i];
        if (actor.category == PE_CATEGORY_NONE) continue;
        if (!actor.hasLocation) continue;
        if (actor.dead) continue;
        if (actor.downed && config.aimIgnoreDowned) continue;
        if (actor.bot && ignoreBot) continue;
        if (actor.friendly && config.aimIgnoreTeam) continue;
        if (config.aimLeakDetect && actor.bot) continue;

        Target candidate{};
        candidate.actor = actor.actor;
        candidate.origin = actor.location;
        candidate.meters = PEDistanceMeters(frame->camera.location, actor.location);
        if (candidate.meters > maxMeters) continue;
        candidate.point = BoneOrFallback(actor, aimBone, candidate.meters);
        const PEVec2 screen = PEWorldToScreen(frame, candidate.point, size);
        if (!screen.valid) continue;
        const float dx = screen.x - crosshair.x;
        const float dy = screen.y - crosshair.y;
        candidate.pixelDistance = std::sqrt(dx * dx + dy * dy);
        if (candidate.pixelDistance > fovLimit * 3.f) continue;

        const PECamera &camera = frame->camera;
        const so_touch::CameraBase base = so_touch::camera_base_from_delta(
            candidate.point.x - camera.location.x,
            candidate.point.y - camera.location.y,
            candidate.point.z - camera.location.z,
            camera.rotation.x, camera.rotation.y, camera.rotation.z);
        candidate.horizontalError = base.horizontal_error;
        candidate.verticalError = base.vertical_error;
        candidate.downed = actor.downed;
        candidate.bot = actor.bot;
        candidate.valid = true;

        if (!best.valid) { best = candidate; continue; }
        if (priority == 1) {                    // 距离优先
            if (candidate.meters < best.meters) best = candidate;
        } else {                                // 角度优先
            if (candidate.pixelDistance < best.pixelDistance) best = candidate;
        }
    }
    return best;
}

- (void)updateWithFrame:(const PEFrame *)frame config:(PEConfig *)config
{
    if (!frame) return;
    const CGSize size = PEScreenPixelSize();
    _viewport = size;
    const uint64_t now = PEMonotonicMs();
    const float dt = _lastUpdateMs ? std::clamp((float)(now - _lastUpdateMs) / 1000.f, .001f, .05f) : .008f;
    _lastUpdateMs = now;
    const int width = (int)size.width;
    const int height = (int)size.height;
    if (width < 4 || height < 4) return;

    const bool wantTouch = config.aimbot;
    const bool wantGyro = config.gyroAim;
    const bool wantTrigger = config.triggerEnabled;
    const bool wantTrack = config.enableBulletTrack;

    int aimBone = config.aimBone;
    int priority = config.aimPriority;
    if (wantTrack && !wantTouch) {
        aimBone = config.bulletTrackBone;
        priority = config.bulletTrackPriority;
    }
    Target target = (wantTouch || wantGyro || wantTrigger || wantTrack)
        ? [self chooseTarget:frame config:config aimBone:aimBone priority:priority
                   ignoreBot:config.aimIgnoreBot fovPixels:config.aimFov]
        : Target{};

    if (target.valid && wantTrack) {
        // 子弹飞行预判：位移 = 目标速度 × 飞行时间 × 预判系数。
        const float bulletSpeed = 900.f;   // 米/秒量级，可在偏移页读到实体后替换
        const float prediction = ClampF(config.aimPrediction, .1f, 2.f, 1.f);
        const float flight = target.meters / std::max(bulletSpeed, 1.f) *
                             config.bulletTrackLeadScale * prediction;
        const PEActor *actor = nullptr;
        for (int i = 0; i < frame->actorCount; ++i)
            if (frame->actors[i].actor == target.actor) { actor = &frame->actors[i]; break; }
        if (actor && actor->hasVelocity) {
            // 速度单位 cm/s，转成米后乘飞行时间，再换回世界单位。
            PEVec3 predicted{target.point.x + actor->velocity.x * flight * .01f,
                             target.point.y + actor->velocity.y * flight * .01f,
                             target.point.z + actor->velocity.z * flight * .01f + 12.f * flight * flight};
            const PEVec2 screen = PEWorldToScreen(frame, predicted, size);
            if (screen.valid) {
                target.point = predicted;
                const CGPoint crosshair = CGPointMake(size.width * .5f, size.height * .5f);
                const float dx = screen.x - crosshair.x, dy = screen.y - crosshair.y;
                target.pixelDistance = std::sqrt(dx * dx + dy * dy);
            }
        }
    }

    // 子弹追踪命中率：每次锁定新目标掷一次，未命中就不自动开火（手瞄仍可用）。
    if (wantTrack && target.valid) {
        if (target.actor != _trackRollActor) {
            _trackRollActor = target.actor;
            _trackRandom = (_trackRandom * 1103515245u + 12345u) ^ (uint32_t)(now & 0x7FFFFFFF);
            const int roll = (int)((_trackRandom >> 8) % 100u);
            _trackRollAllowed = roll < (int)ClampF(config.bulletTrackProbability, 0.f, 100.f, 60.f);
        }
    } else if (!target.valid) {
        _trackRollActor = 0;
    }

    const CGPoint crosshair = CGPointMake(size.width * .5f, size.height * .5f);
    const PEVec2 projected = target.valid ? PEWorldToScreen(frame, target.point, size) : PEVec2{-9999.f, -9999.f, false};
    _lockedActor = target.valid ? target.actor : kNoTarget;
    _lockedScreenPoint = projected.valid ? CGPointMake(projected.x, projected.y) : CGPointZero;

    const bool targetChanged = target.actor != _lastTargetActor;
    if (targetChanged && _lastTargetActor && !target.valid) {
        // 目标丢失：与 Android ResetTouchAimbot(false) 同语义，保留 cooldown。
        so_touch::reset_control(_soState);
        PEHIDTouchUp(kTouchSlot, (int)(size.width * .6f), (int)(size.height * .5f), width, height);
        _session.active = false;
        _touchActive = NO;
    }
    _lastTargetActor = target.valid ? target.actor : 0;

    // ---- 自适应强度：误差收敛则加力，反复越界则减力 ----
    static float previousDistance = -1.f;
    if (config.aimAdaptive || config.aimAdaptiveSoftLock) {
        if (target.valid) {
            if (previousDistance < 0.f) previousDistance = target.pixelDistance;
            // aimSmooth 越大，增益变化越柔（0 直接跟随误差，0.9 几乎锁定当前增益）。
            const float smooth = ClampF(config.aimSmooth, 0.f, .9f, .35f);
            float goal = _adaptiveStrength;
            const float delta = previousDistance - target.pixelDistance;
            if (delta > 1.f) goal = std::min(100.f, _adaptiveStrength + 1.6f);
            else if (delta < -2.f) goal = std::max(8.f, _adaptiveStrength - 2.2f);
            _adaptiveStrength += (goal - _adaptiveStrength) * (1.f - smooth);
            previousDistance = target.pixelDistance;
        } else {
            previousDistance = -1.f;
            _adaptiveStrength += (50.f - _adaptiveStrength) * .05f;
        }
    } else {
        previousDistance = -1.f;
        _adaptiveStrength = ClampF(config.aimStrength, 1.f, 100.f, 50.f);
    }

    // ---- 触摸自瞄 ----
    if (wantTouch && target.valid && frame->camera.valid) {
        so_touch::Frame soFrame{};
        soFrame.projected_x = projected.x;
        soFrame.projected_y = projected.y;
        soFrame.horizontal_error = target.horizontalError;
        soFrame.dt_seconds = dt;
        soFrame.now_ms = now;
        soFrame.screen_width = width;
        soFrame.screen_height = height;
        soFrame.firing = frame->firing;
        soFrame.projection_valid = projected.valid;
        soFrame.within_camera_fov = so_touch::within_camera_fov(
            target.horizontalError, target.verticalError, frame->camera.fov, 0.f, false, width, height);

        _soConfig.strength = (int32_t)std::clamp(_adaptiveStrength, 1.f, 100.f);
        _soConfig.recoil = (int32_t)std::clamp(config.aimRecoil, 0.f, 100.f);
        _soConfig.invert_first = config.touchAimReverseX;
        _soConfig.invert_second = config.touchAimReverseY;

        // 贝塞尔轨迹：仅在开启时改写投影点，形成人类化弧线。
        aim_curve::Settings curveSettings{};
        curveSettings.enabled = config.aimCurveEnabled;
        curveSettings.randomStart = config.aimCurveRandomStart;
        curveSettings.durationMs = config.aimCurveMs;
        if (curveSettings.enabled) {
            const aim_curve::Point curved = aim_curve::Step(_curveState, curveSettings, target.actor, now,
                                                            (float)(crosshair.x - projected.x),
                                                            (float)(crosshair.y - projected.y));
            soFrame.projected_x = (float)(crosshair.x - curved.x);
            soFrame.projected_y = (float)(crosshair.y - curved.y);
        }

        const so_touch::Output output = so_touch::step(_soState, _soConfig, soFrame);
        const so_touch::SessionPlan plan = so_touch::plan_session(_session, output);
        if (plan.up) PEHIDTouchUp(kTouchSlot, (int)(size.width * .6f), (int)(size.height * .5f), width, height);
        if (plan.down) PEHIDTouchDown(kTouchSlot, plan.down_x, plan.down_y, width, height);
        if (plan.move) PEHIDTouchMove(kTouchSlot, plan.move_x, plan.move_y, width, height);
        _touchActive = plan.down || (plan.move && _session.active);
        _touchAiming = _touchActive;
    } else if (_touchActive) {
        so_touch::Output release;
        release.release = true;
        release.anchor_x = (float)size.width * .6f;
        release.anchor_y = (float)size.height * .5f;
        so_touch::plan_session(_session, release);
        PEHIDTouchUp(kTouchSlot, (int)release.anchor_x, (int)release.anchor_y, width, height);
        _touchActive = NO;
        _touchAiming = NO;
        _soState.previous_iteration_ms = now;
    }

    // ---- 陀螺仪辅助：CoreMotion 读姿态，用触摸位移模拟视角拖动 ----
    if (wantGyro && _motion.deviceMotion && target.valid) {
        const CMRotationRate rate = _motion.deviceMotion.rotationRate;
        const float gain = ClampF(config.gyroStrength, 1.f, 100.f, 50.f) / 100.f;
        const float limitPixels = std::max(config.gyroFov, 20.f);
        float dx = std::clamp((float)(crosshair.x - projected.x) * .12f * gain, -6.f, 6.f);
        float dy = std::clamp((float)(crosshair.y - projected.y) * .12f * gain, -6.f, 6.f);
        if (config.gyroReverseX) dx = -dx;
        if (config.gyroReverseY) dy = -dy;
        // 手部抖动补偿：设备自身转动方向相反地抵消，避免跟随抖动。
        dx += std::clamp((float)rate.y * 40.f * gain, -4.f, 4.f);
        dy += std::clamp((float)rate.x * 40.f * gain, -4.f, 4.f);
        if (std::fabs(dx) > .05f || std::fabs(dy) > .05f) {
            static int gyroX = 0, gyroY = 0;
            static bool gyroDown = false;
            const int anchorX = (int)(size.width * .5f);
            const int anchorY = (int)(size.height * .5f);
            if (!gyroDown) {
                gyroX = anchorX;
                gyroY = anchorY;
                PEHIDTouchDown(kGyroSlot, gyroX, gyroY, width, height);
                gyroDown = true;
            }
            gyroX = (int)std::clamp(gyroX + dx, 4.f, (float)width - 5.f);
            gyroY = (int)std::clamp(gyroY + dy, 4.f, (float)height - 5.f);
            PEHIDTouchMove(kGyroSlot, gyroX, gyroY, width, height);
            if (std::fabs((float)gyroX - anchorX) > limitPixels || std::fabs((float)gyroY - anchorY) > limitPixels) {
                PEHIDTouchUp(kGyroSlot, gyroX, gyroY, width, height);
                gyroDown = false;
            }
        }
        _gyroActive = YES;
    } else if (_gyroActive) {
        PEHIDTouchUp(kGyroSlot, (int)(size.width * .5f), (int)(size.height * .5f), width, height);
        PEHIDTouchUp(kGyroSlot, (int)(size.width * .5f), (int)(size.height * .5f), width, height);
        _gyroActive = NO;
    }

    // ---- 子弹追踪自动开火：命中率通过后按配置的开火点连点 ----
    if (wantTrack && config.bulletTrackAutoTrigger && target.valid && _trackRollAllowed) {
        const int trackX = (int)(size.width * ClampF(config.bulletTrackTriggerX, .01f, .99f, .85f));
        const int trackY = (int)(size.height * ClampF(config.bulletTrackTriggerY, .01f, .99f, .72f));
        const bool trackScopeOk = !config.triggerScopeOnly || frame->aiming;
        if (trackScopeOk && now - _triggerDownAtMs >= (uint64_t)std::max(config.triggerTapIntervalMs, 40)) {
            PEHIDTap(13, trackX, trackY, width, height, 18);
            _triggerDownAtMs = now;
            _triggerHolding = YES;
        }
    } else if (_triggerHolding && !wantTrigger) {
        PEHIDTouchUp(13, (int)(size.width * .5f), (int)(size.height * .5f), width, height);
        _triggerHolding = NO;
    }

    // ---- 扳机：独立选目标（部位/优先级/FOV/忽略人机都单列，与自瞄互不干扰）----
    const int triggerX = (int)(size.width * ClampF(config.triggerX, 0.01f, 0.99f, .85f));
    const int triggerY = (int)(size.height * ClampF(config.triggerY, 0.01f, 0.99f, .75f));
    if (wantTrigger) {
        Target triggerTarget = [self chooseTarget:frame config:config aimBone:config.triggerBone
                                       priority:config.triggerPriority ignoreBot:config.triggerIgnoreBot
                                      fovPixels:config.triggerFov];
        const bool scopeOk = !config.triggerScopeOnly || frame->aiming;
        bool inRange = false;
        if (triggerTarget.valid && scopeOk) {
            // triggerLinkMode 0：必须压到部位点容差内；1：只要在 FOV 圈内就直接压枪开火。
            inRange = config.triggerLinkMode == 1 ||
                      triggerTarget.pixelDistance <= std::max(config.triggerTolerance, 1.f);
            // 扳机自己的倒地过滤：倒地目标不开火（自瞄那侧用 aimIgnoreDowned 单独控制）。
            if (config.triggerIgnoreDowned && triggerTarget.downed) inRange = false;
        }
        if (inRange) {
            if (_triggerSinceMs == 0) _triggerSinceMs = now;
            const uint64_t confirm = (uint64_t)std::max(config.triggerConfirmMs, 0);
            if (now - _triggerSinceMs >= confirm) {
                if (config.triggerFireMode == 1) {
                    if (now - _triggerDownAtMs >= (uint64_t)std::max(config.triggerTapIntervalMs, 30)) {
                        PEHIDTap(kTriggerSlot, triggerX, triggerY, width, height, 18);
                        _triggerDownAtMs = now;
                        _triggerHolding = YES;
                    }
                } else if (!_triggerHolding) {
                    PEHIDTouchDown(kTriggerSlot, triggerX, triggerY, width, height);
                    _triggerDownAtMs = now;
                    _triggerHolding = YES;
                } else {
                    _triggerDownAtMs = now;
                }
            }
        } else {
            _triggerSinceMs = 0;
            if (_triggerHolding) {
                PEHIDTouchUp(kTriggerSlot, triggerX, triggerY, width, height);
                _triggerHolding = NO;
            }
        }
    } else {
        _triggerSinceMs = 0;
        if (_triggerHolding) {
            PEHIDTouchUp(kTriggerSlot, triggerX, triggerY, width, height);
            _triggerHolding = NO;
        }
    }

    // ---- 自动动作：闪身 / 连跳 ----
    if (config.autoFlash && target.valid && target.meters <= std::max(config.autoFlashDistance, 1.f)) {
        if (now - _lastAutoFlashMs > 260) {
            PEHIDTap(11, (int)(size.width * ClampF(config.autoFlashX, .01f, .99f, .85f)),
                     (int)(size.height * ClampF(config.autoFlashY, .01f, .99f, .65f)), width, height, 40);
            _lastAutoFlashMs = now;
        }
    }
    if (config.bunnyHop) {
        if (now - _lastBunnyHopMs >= (uint64_t)std::max(config.bunnyHopIntervalMs, 120)) {
            PEHIDTap(12, (int)(size.width * ClampF(config.bunnyHopX, .01f, .99f, .90f)),
                     (int)(size.height * ClampF(config.bunnyHopY, .01f, .99f, .80f)), width, height, 30);
            _lastBunnyHopMs = now;
        }
    }
}

@end
