%% clean_plot_coupling_identification.m
% 耦合辨识数据清洗与绘图
% 数据: coupling_identification_20261202.csv
%   coupling : 直行指令 drive_cmd 与转弯指令 turn_cmd 同时变化,
%              用于辨识两通道之间的耦合特性
% 输出 (每个 run 一张图):
%   1) drive_cmd / turn_cmd vs 时间
%   2) 线速度 v_forward_mps vs 时间 (原始+平滑)
%   3) 角速度 yaw_rate_degs vs 时间 (原始+平滑)
%   4) position_x / position_y 相对起点变化量
%   另附一张耦合散点图: 直行响应受 turn_cmd 影响 / 转弯响应受 drive_cmd 影响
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
                      'coupling_identification_20261202.csv');
POS_STATES = 1;     % 保留的定位状态 (1=固定解; 想保留浮点解改为 [1 2])
BAD_RUNS   = [151655 151719 151944];  % 不可用数据段: 151655速度信号异常, 151719转弯增益符号相反
K_MAD      = 5;     % 野点门限 (中值绝对偏差倍数)
WIN        = 21;    % 滑动中值窗口 (样本数, 20Hz 约 1s)
SMOOTH_WIN = 11;    % 绘图平滑窗口 (约 0.5s)

%% ---------------- 读取 + 清洗 ----------------
T = readtable(csvFile);
T = cleanTable(T, POS_STATES, K_MAD, WIN);
T = T(~ismember(T.run, BAD_RUNS), :);

runs = unique(T.run);
fprintf('共 %d 行有效数据, %d 个 run\n', height(T), numel(runs));

%% ---------------- 逐 run 绘图 ----------------
for r = runs.'
    Tr = T(T.run == r, :);
    t  = Tr.ros_time - Tr.ros_time(1);
    dx = Tr.position_x - Tr.position_x(1);
    dy = Tr.position_y - Tr.position_y(1);

    figure('Name', sprintf('coupling run %d', r), ...
           'Position', [60 60 1150 800]);

    % 1) 双通道控制指令
    subplot(4,1,1); hold on; grid on;
    plot(t, Tr.drive_cmd, 'LineWidth', 1);
    plot(t, Tr.turn_cmd,  'LineWidth', 1);
    ylabel('控制指令'); title(sprintf('coupling run %d', r));
    legend('drive\_cmd', 'turn\_cmd', 'Location', 'best');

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

    % 4) 位置变化量
    subplot(4,1,4); hold on; grid on;
    plot(t, dx, 'LineWidth', 1);
    plot(t, dy, 'LineWidth', 1);
    ylabel('\Deltaposition (m)'); xlabel('t (s)');
    legend('\Deltax', '\Deltay', 'Location', 'best');
end

%% ---------------- 耦合特性散点 ----------------
vS   = movmean(T.v_forward_mps, SMOOTH_WIN);
yawS = movmean(T.yaw_rate_degs, SMOOTH_WIN);

figure('Name', '耦合特性', 'Position', [120 120 1100 420]);

subplot(1,2,1); hold on; grid on;
scatter(T.turn_cmd, vS, 8, T.drive_cmd, 'filled');
colorbar; colormap turbo;
xlabel('turn\_cmd'); ylabel('v (m/s)');
title('直行速度 vs 转弯指令 (颜色=drive\_cmd)');

subplot(1,2,2); hold on; grid on;
scatter(T.drive_cmd, yawS, 8, T.turn_cmd, 'filled');
colorbar; colormap turbo;
xlabel('drive\_cmd'); ylabel('角速度 (deg/s)');
title('转弯角速度 vs 直行指令 (颜色=turn\_cmd)');

sgtitle('耦合辨识 (coupling\_identification\_20261202)');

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
