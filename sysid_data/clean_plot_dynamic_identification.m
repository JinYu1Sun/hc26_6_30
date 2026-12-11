%% clean_plot_dynamic_identification.m
% 动态辨识数据清洗与绘图
% 数据: dynamic_identification_20261202.csv
%   dynamic_forward : 直行通道动态激励 (drive_cmd 变化, turn_cmd = 0)
%   dynamic_turn    : 转弯通道动态激励 (turn_cmd 变化, drive_cmd = 0)
% 输出 (每个 run 一张图):
%   1) 控制指令 vs 时间
%   2) 线速度 v_forward_mps vs 时间 (原始+平滑)
%   3) 角速度 yaw_rate_degs vs 时间 (原始+平滑)
%   4) position_x / position_y 相对起点变化量 + 平面轨迹
%
% 清洗步骤:
%   - 删除关键列含 NaN 的行
%   - 按 ros_time 排序并去除重复/回退时间戳
%   - 仅保留 position_state == POS_STATES 的行
%   - 速度/角速度野点剔除 (滑动中值 + MAD 门限), 线性插值填补
%   - 位置变化量以每个 run 起点为原点

clear; clc; close all;

%% ---------------- 参数 ----------------
csvFile    = fullfile(fileparts(mfilename('fullpath')), ...
                      'dynamic_identification_20261202.csv');
POS_STATES = 1;     % 保留的定位状态 (1=固定解; 想保留浮点解改为 [1 2])
K_MAD      = 5;     % 野点门限 (中值绝对偏差倍数)
WIN        = 21;    % 滑动中值窗口 (样本数, 20Hz 约 1s)
SMOOTH_WIN = 11;    % 绘图平滑窗口 (约 0.5s)

%% ---------------- 读取 + 清洗 ----------------
T = readtable(csvFile);
T = cleanTable(T, POS_STATES, K_MAD, WIN);

runs = unique(T.run);
fprintf('共 %d 行有效数据, %d 个 run\n', height(T), numel(runs));

%% ---------------- 逐 run 绘图 ----------------
for r = runs.'
    Tr = T(T.run == r, :);
    modeStr = Tr.mode{1};
    t  = Tr.ros_time - Tr.ros_time(1);
    dx = Tr.position_x - Tr.position_x(1);
    dy = Tr.position_y - Tr.position_y(1);

    if contains(modeStr, 'forward')
        cmd = Tr.drive_cmd;  cmdName = '直行指令 drive_cmd';
    else
        cmd = Tr.turn_cmd;   cmdName = '转弯指令 turn_cmd';
    end

    figure('Name', sprintf('dynamic run %d (%s)', r, modeStr), ...
           'Position', [60 60 1150 800]);

    % 1) 控制指令
    subplot(4,1,1);
    plot(t, cmd, 'LineWidth', 1); grid on;
    ylabel('控制指令');
    title(sprintf('run %d — %s', r, modeStr), 'Interpreter', 'none');

    % 2) 线速度
    subplot(4,1,2); hold on; grid on;
    plot(t, Tr.v_forward_mps, Color=[0.7 0.7 0.7]);
    plot(t, movmean(Tr.v_forward_mps, SMOOTH_WIN), 'LineWidth', 1.2);
    ylabel('v (m/s)'); legend('清洗后原始', '平滑', 'Location', 'best');

    % 3) 角速度
    subplot(4,1,3); hold on; grid on;
    plot(t, Tr.yaw_rate_degs, Color=[0.7 0.7 0.7]);
    plot(t, movmean(Tr.yaw_rate_degs, SMOOTH_WIN), 'LineWidth', 1.2);
    ylabel('角速度 (deg/s)');

    % 4) 位置变化量 + 轨迹
    subplot(4,1,4); hold on; grid on;
    yyaxis left
    plot(t, dx, 'LineWidth', 1);
    plot(t, dy, 'LineWidth', 1);
    ylabel('\Deltaposition (m)'); xlabel('t (s)');
    legend('\Deltax', '\Deltay', 'Location', 'best');
    sgtitle(sprintf('%s (run %d): %s', modeStr, r, cmdName), 'Interpreter', 'none');

    % 单独一张: 指令与响应同图对比 (归一化) + 平面轨迹
    figure('Name', sprintf('dynamic run %d 对比/轨迹', r), ...
           'Position', [140 140 1100 420]);

    subplot(1,2,1); hold on; grid on;
    if contains(modeStr, 'forward')
        resp = Tr.v_forward_mps;  respName = 'v (m/s)';
    else
        resp = Tr.yaw_rate_degs;  respName = '角速度 (deg/s)';
    end
    yyaxis left;  plot(t, cmd,  'LineWidth', 1); ylabel('控制指令');
    yyaxis right; plot(t, movmean(resp, SMOOTH_WIN), 'LineWidth', 1.2);
    ylabel(respName); xlabel('t (s)');
    title(sprintf('%s: 指令 vs 响应', modeStr), 'Interpreter', 'none');
    legend('指令', '响应(平滑)', 'Location', 'best');

    subplot(1,2,2); hold on; grid on; axis equal;
    plot(dx, dy, 'LineWidth', 1);
    plot(dx(1), dy(1), 'go', 'MarkerFaceColor', 'g');
    plot(dx(end), dy(end), 'rs', 'MarkerFaceColor', 'r');
    xlabel('\Deltax (m)'); ylabel('\Deltay (m)');
    title('平面轨迹 (相对起点)'); legend('轨迹', '起点', '终点', 'Location', 'best');
end

%% ================= 局部函数 =================
function T = cleanTable(T, posStates, kMad, win)
    keyCols = {'ros_time','drive_cmd','turn_cmd', ...
               'v_forward_mps','yaw_rate_degs','position_x','position_y'};
    bad = false(height(T),1);
    for c = keyCols
        bad = bad | isnan(T.(c{1}));
    end
    T(bad,:) = [];

    T = sortrows(T, 'ros_time');
    T = T([true; diff(T.ros_time) > 0], :);

    T = T(ismember(T.position_state, posStates), :);

    T.v_forward_mps = despike(T.v_forward_mps, kMad, win);
    T.yaw_rate_degs = despike(T.yaw_rate_degs, kMad, win);
end

function x = despike(x, k, win)
    med  = movmedian(x, win);
    dev  = abs(x - med);
    sig  = 1.4826 * movmedian(dev, win);
    thr  = max(k * sig, 1e-6);
    x(dev > thr) = NaN;
    x = fillmissing(x, 'linear', 'EndValues', 'nearest');
end
