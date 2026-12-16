# Extend the pinned SDL Wii driver with the IR camera. SDL owns Bluetooth HID,
# extension handshakes, MotionPlus, buttons and rumble. Four touchpad fingers
# carry the camera's dots to the host layer, without opening the HID device twice.
set(wii_driver "${sdl3_SOURCE_DIR}/src/joystick/hidapi/SDL_hidapi_wii.c")
file(READ "${wii_driver}" wii_source)
if(wii_source MATCHES "Qilin Wii IR support")
    return()
endif()

function(wii_replace before after)
    string(FIND "${wii_source}" "${before}" found)
    if(found EQUAL -1)
        message(FATAL_ERROR "SDL Wii driver changed: review the IR camera patch")
    endif()
    string(REPLACE "${before}" "${after}" wii_source "${wii_source}")
    set(wii_source "${wii_source}" PARENT_SCOPE)
endfunction()

wii_replace("#include \"SDL_hidapi_nintendo.h\"" [=[
#include "SDL_hidapi_nintendo.h"
#include "qilin/host/wii_ir.h" // Qilin Wii IR support
]=])

wii_replace("return k_eWiiInputReportIDs_ButtonData5;" "return k_eWiiInputReportIDs_ButtonData7;")

wii_replace("    // Initialize player index (needed for setting LEDs)" [=[
    // Qilin: enable the IR camera in basic mode alongside accel and extension data.
    if (ctx->m_eExtensionControllerType == k_eWiiExtensionControllerType_None ||
        ctx->m_eExtensionControllerType == k_eWiiExtensionControllerType_Nunchuk) {
        const Uint8 on[] = { 0x13, 0x04 };
        const Uint8 on2[] = { 0x1a, 0x04 };
        const Uint8 enable[] = { 0x08 };
        const Uint8 sensitivity1[] = { 0x02, 0x00, 0x00, 0x71, 0x01, 0x00, 0xaa, 0x00, 0x64 };
        const Uint8 sensitivity2[] = { 0x63, 0x03 };
        const Uint8 basic[] = { 0x01 };
        SDL_PrivateJoystickAddTouchpad(joystick, 4);
        const bool camera_enabled = WriteOutput(ctx, on, sizeof(on), true) &&
                                    WriteOutput(ctx, on2, sizeof(on2), true);
        SDL_Delay(50); // allow the camera to start before its registers are written
        if (!camera_enabled || !WriteRegister(ctx, 0xb00030, enable, sizeof(enable), true) ||
            !WriteRegister(ctx, 0xb00000, sensitivity1, sizeof(sensitivity1), true) ||
            !WriteRegister(ctx, 0xb0001a, sensitivity2, sizeof(sensitivity2), true) ||
            !WriteRegister(ctx, 0xb00033, basic, sizeof(basic), true) ||
            !WriteRegister(ctx, 0xb00030, enable, sizeof(enable), true)) {
            SDL_Log("Wii Remote IR camera setup failed: %s", SDL_GetError());
        }
    }

    // Initialize player index (needed for setting LEDs)
]=])

wii_replace("    // IR camera data is not supported" [=[
    if (ctx->m_rgucReadBuffer[0] == k_eWiiInputReportIDs_ButtonData7) {
        QilinWiiIrDot dots[4];
        unsigned i;
        qilin_wii_ir_decode(ctx->m_rgucReadBuffer + 6, dots);
        for (i = 0; i < 4; ++i) {
            SDL_SendJoystickTouchpad(ctx->timestamp, joystick, 0, i, dots[i].visible,
                                    dots[i].x / 1023.0f, dots[i].y / 767.0f,
                                    dots[i].visible ? 1.0f : 0.0f);
        }
    }
]=])

wii_replace([=[        GetExtensionData(&data, ctx->m_rgucReadBuffer + 16, 6);]=] [=[
        GetAccelerometer(&data, ctx->m_rgucReadBuffer + 3);
        GetExtensionData(&data, ctx->m_rgucReadBuffer + 16, 6);
]=])
# Qilin: switch Wii MotionPlus on under Linux too. SDL leaves it to the kernel's
# hid-wiimote there, but this driver owns the remote through hidraw (and a
# Mayflash DolphinBar never loads hid-wiimote), so nothing turned it on and
# Wii Sports Resort got no gyro.
wii_replace([=[
#ifdef SDL_PLATFORM_LINUX
    /* Linux drivers maintain a lot of state around the Motion Plus
     * extension, so don't mess with it here.
     */
#else
    WriteRegister(ctx, 0xA600FE, &mode, sizeof(mode), true);

    ctx->m_ucMotionPlusMode = mode;
#endif // LINUX
]=] [=[
    WriteRegister(ctx, 0xA600FE, &mode, sizeof(mode), true);

    ctx->m_ucMotionPlusMode = mode;
]=])

# Qilin: MotionPlus pitch and yaw come out reversed against the remote's
# accelerometer (SDL's accelerometer axes are right: x right, y up, z toward the
# player). Turning up read as down and right as left, and the game, which trusts
# gravity while the remote is still, kept dragging the sword back the other way.
wii_replace("        values[0] = -((float)z / GYRO_RES_PER_DEGREE) * SDL_PI_F / 180.0f;"
            "        values[0] = ((float)z / GYRO_RES_PER_DEGREE) * SDL_PI_F / 180.0f;")
wii_replace("        values[1] = ((float)x / GYRO_RES_PER_DEGREE) * SDL_PI_F / 180.0f;"
            "        values[1] = -((float)x / GYRO_RES_PER_DEGREE) * SDL_PI_F / 180.0f;")
# Qilin: the accelerometer by the remote's own calibration (its zero and 1 g, in
# its memory at 0x16) rather than SDL's nominal 512 and 100 a g: one remote here
# was 0.1 g off on each axis and 6-12% over scale, enough for the game, which
# trusts gravity while the remote is still, to pull a held sword off its aim.
wii_replace("    Uint64 m_ulNextMotionPlusCheck;" [=[
    Uint64 m_ulNextMotionPlusCheck;
    bool m_bAccelCalibrated;    // Qilin: m_rgsAccelZero and m_rgsAccelOneG read from the remote
    Sint16 m_rgsAccelZero[3];
    Sint16 m_rgsAccelOneG[3];]=])
wii_replace("    GetMotionPlusState(ctx, &ctx->m_bMotionPlusPresent, &ctx->m_ucMotionPlusMode);" [=[
    // Its memory (0x00), not its registers (0x04, what ReadRegister reads).
    const Uint8 read_calibration[] = { k_eWiiOutputReportIDs_ReadMemory, 0x00, 0x00, 0x00, 0x16, 0x00, 10 };
    if (WriteOutput(ctx, read_calibration, sizeof(read_calibration), true) &&
        ReadInputSync(ctx, k_eWiiInputReportIDs_ReadMemory, NULL) && (ctx->m_rgucReadBuffer[3] & 0x0f) == 0) {
        const Uint8 *c = ctx->m_rgucReadBuffer + 6;
        int i;
        ctx->m_bAccelCalibrated = true;
        for (i = 0; i < 3; ++i) {
            const int shift = 4 - 2 * i;
            ctx->m_rgsAccelZero[i] = (Sint16)((c[i] << 2) | ((c[3] >> shift) & 0x03));
            ctx->m_rgsAccelOneG[i] = (Sint16)((c[4 + i] << 2) | ((c[7] >> shift) & 0x03));
            if (ctx->m_rgsAccelOneG[i] - ctx->m_rgsAccelZero[i] < 50) {
                ctx->m_bAccelCalibrated = false;  // blank or unreadable: keep SDL's nominal values
            }
        }
    }

    GetMotionPlusState(ctx, &ctx->m_bMotionPlusPresent, &ctx->m_ucMotionPlusMode);]=])
wii_replace("    z = ((data->rgucAccelerometer[2] << 2) | ((data->rgucBaseButtons[1] >> 5) & 0x02)) - 0x200;" [=[
    z = ((data->rgucAccelerometer[2] << 2) | ((data->rgucBaseButtons[1] >> 5) & 0x02)) - 0x200;
    if (ctx->m_bAccelCalibrated) {  // into SDL's nominal units: 100 a g about 0x200
        x = (Sint16)((x + 0x200 - ctx->m_rgsAccelZero[0]) * ACCEL_RES_PER_G / (ctx->m_rgsAccelOneG[0] - ctx->m_rgsAccelZero[0]));
        y = (Sint16)((y + 0x200 - ctx->m_rgsAccelZero[1]) * ACCEL_RES_PER_G / (ctx->m_rgsAccelOneG[1] - ctx->m_rgsAccelZero[1]));
        z = (Sint16)((z + 0x200 - ctx->m_rgsAccelZero[2]) * ACCEL_RES_PER_G / (ctx->m_rgsAccelOneG[2] - ctx->m_rgsAccelZero[2]));
    }]=])
file(WRITE "${wii_driver}" "${wii_source}")
