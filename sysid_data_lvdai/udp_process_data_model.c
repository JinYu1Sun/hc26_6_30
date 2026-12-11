/* =========================================================================
 * 速度/转速 -> 控制指令 辨识模型 (替换原手写公式)
 * -------------------------------------------------------------------------
 * 三种控制模式显式分支:
 *   1) 纯直行 (v!=0, yaw==0): 单通道分段反解, 转弯给死区中心
 *   2) 纯转弯 (v==0, yaw!=0): 单通道分段反解, 直行给中位
 *   3) 耦合控制 (v!=0, yaw!=0):
 *      直行不受转弯影响(耦合残差R2=0.001, 已验证) -> 仍用单通道反解;
 *      转弯受直行交叉抑制 (w += W_CPL*d~*t~, p=3e-67) -> 闭式修正
 * 来源: sysid_data_lvdai 系统辨识 (20261207-1208), lvdai_models.mat
 *   直行分段标定 R2=0.9962 | 转弯分段标定 R2=0.9933
 * 有效范围: v ∈ [-0.85, +0.83] m/s, yaw ∈ [-40, +38.5] deg/s, 超出靠饱和边界
 * ========================================================================= */
#define U0_D   1500.0f    /* 直行指令中位 */
#define F_BP1  1225.0f    /* 左饱和边界(最大前进) */
#define F_BP2  1425.0f    /* 左死区边 */
#define F_BP3  1575.0f    /* 右死区边 */
#define F_BP4  1800.0f    /* 右饱和边界(最大倒车) */
#define F_KL  (-4.0317e-3f)   /* v>0 侧: v = K*(cmd-1425) */
#define F_KR  (-3.9325e-3f)   /* v<0 侧 */
#define F_YL   0.8281f        /* 前进平台速度 */
#define F_YR  (-0.8466f)      /* 倒车平台速度 */

#define T_BP1  1260.0f    /* 左饱和边界 */
#define T_BP2  1440.0f    /* 左死区边 */
#define T_BP3  1570.0f    /* 右死区边 */
#define T_BP4  1720.0f    /* 右饱和边界 */
#define T_KL   0.22978f   /* w<0 侧斜率 deg/s每指令 */
#define T_KR   0.26756f   /* w>0 侧 */
#define T_YR   38.499f    /* 正转平台 */
#define T_YL  (-40.378f)  /* 反转平台 */
#define U0_T   1494.9f    /* 转弯指令零点(实测, 非理论1500) */
#define T_MID  1505.0f    /* 转弯死区中心(=(1440+1570)/2) */

#define W_CPL  (-1.51912e-4f)  /* w通道交叉项: w += W_CPL * d~ * t~ */

/* 小信号死区: 与标定分辨率一致, 防止微小期望导致爬行/抖动 */
#define V_EPS  0.02f      /* m/s  低于此速度视为停车 */
#define W_EPS  0.5f       /* deg/s 低于此转速视为不转 */

/* 直行反解: 速度(m/s) -> 指令. 分段: 平台/线性/死区 */
static float inv_drive(float v)
{
    if (v >= F_YL)  return F_BP1;              /* 饱和: 最大前进 */
    if (v > 0.0f)   return F_BP2 + v / F_KL;   /* 线性(前) */
    if (v == 0.0f)  return U0_D;               /* 死区中位, 停车 */
    if (v > F_YR)   return F_BP3 + v / F_KR;   /* 线性(后) */
    return F_BP4;                              /* 饱和: 最大倒车 */
}

/* 转弯反解: 转速(deg/s) + 直行耦合 -> 指令. 闭式解, 无迭代.
 * 线性区: w = kT*(cmd-edge) + W_CPL*d~*(cmd-U0_T)
 *   => cmd = (w + kT*edge + W_CPL*d~*U0_T) / (kT + W_CPL*d~)
 * 纯转弯时传 d_tilde=0, 退化为无耦合分段反解. */
static float inv_turn(float w, float d_tilde)
{
    float kT, edge, c, cmd;
    if (w >= T_YR) return T_BP4;
    if (w <= T_YL) return T_BP1;
    if (w > 0.0f) { kT = T_KR; edge = T_BP3; }
    else          { kT = T_KL; edge = T_BP2; }
    c = W_CPL * d_tilde;                       /* 直行对转弯增益的抑制量 */
    cmd = (w + kT * edge + c * U0_T) / (kT + c);
    if (cmd > T_BP2 && cmd < T_BP3) cmd = T_MID;   /* 死区吸附 */
    return cmd;
}
/* ========================================================================= */

uint8_t udp_process_data(void)
{
    if (g_lwip_send_flag & (1 << 5))
    {
        if (g_lwip_send_flag & (1 << 6))
        {
            g_lwip_send_flag &= ~(1 << 6);

            /* 域控原始数据: 测试模式(byte14==2)为 PWM 脉宽, 模型模式为 速度/角速度 x10000 */
            float v_raw   = (float)(int32_t)((g_lwip_demo_recvbuf[4] << 24) |
                                             (g_lwip_demo_recvbuf[5] << 16) |
                                             (g_lwip_demo_recvbuf[6] << 8)  |
                                             g_lwip_demo_recvbuf[7]);
            float yaw_raw = (float)(int32_t)((g_lwip_demo_recvbuf[8] << 24) |
                                             (g_lwip_demo_recvbuf[9] << 16) |
                                             (g_lwip_demo_recvbuf[10] << 8) |
                                             g_lwip_demo_recvbuf[11]);

            float drive_cmd, turn_cmd;
            float v, yaw;

            if (g_lwip_demo_recvbuf[14] == 2)
            {
                /* 标定测试模式: 域控发什么 PWM 就输出什么 PWM, 不做任何换算 */
                drive_cmd = v_raw;
                turn_cmd  = yaw_raw;
                v = v_raw;
                yaw = yaw_raw;
            }
            else
            {
                v = v_raw / 10000.0f;
                yaw = yaw_raw / 10000.0f;
                yaw *= 57.2957795f;   /* rad/s -> deg/s */

                /* 小信号吸附: 防止死区边缘爬行 */
                if (v > -V_EPS && v < V_EPS)     v   = 0.0f;
                if (yaw > -W_EPS && yaw < W_EPS) yaw = 0.0f;

                if (v != 0.0f && yaw == 0.0f)
                {
                    /* ---- 模式1: 纯直行 ---- */
                    drive_cmd = inv_drive(v);
                    turn_cmd  = T_MID;                 /* 转弯给死区中心, 不偏转 */
                }
                else if (v == 0.0f && yaw != 0.0f)
                {
                    /* ---- 模式2: 纯转弯 ---- */
                    drive_cmd = U0_D;                  /* 直行给中位 */
                    turn_cmd  = inv_turn(yaw, 0.0f);   /* 无耦合 */
                }
                else if (v != 0.0f && yaw != 0.0f)
                {
                    /* ---- 模式3: 耦合控制(直行+转弯) ----
                     * 直行: 分段反解(转弯对速度无影响, 残差R2=0.001)
                     * 转弯: 分段反解 + 直行交叉抑制修正 */
                    drive_cmd = inv_drive(v);
                    turn_cmd  = inv_turn(yaw, drive_cmd - U0_D);
                }
                else
                {
                    /* 停车 */
                    drive_cmd = U0_D;
                    turn_cmd  = T_MID;
                }
            }

            if (drive_cmd < 1200.0f) drive_cmd = 1200.0f;
            if (drive_cmd > 1800.0f) drive_cmd = 1800.0f;
            if (turn_cmd  < 1170.0f) turn_cmd  = 1170.0f;
            if (turn_cmd  > 1830.0f) turn_cmd  = 1830.0f;

            vehicle_data.PC_speed = drive_cmd;
            vehicle_data.PC_rpm   = turn_cmd;
            vehicle_data.PC_mower_height = 11-(uint8_t)g_lwip_demo_recvbuf[13];
            vehicle_data.PC_mower_speed  = (uint16_t)g_lwip_demo_recvbuf[12];
            vehicle_data.PC_control_flag = g_lwip_demo_recvbuf[14];

            printf("v=%.2f yaw=%.2f -> drive=%d turn=%d\r\n",
                   v, yaw, (int)drive_cmd, (int)turn_cmd);

            if (g_lwip_demo_recvbuf[0] == 'V' && g_lwip_demo_recvbuf[1] == 'E' &&
                g_lwip_demo_recvbuf[2] == 'H' && g_lwip_demo_recvbuf[3] == 'C')
            {
                return 1;
            }
        }
        return 0;
    }
    else
    {
        /* 连接丢失后尝试重建 */
        lwip_demo();
        return 0;
    }
}
