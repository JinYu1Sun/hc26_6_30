%% clean_plot_static_calibration.m
% 静态标定数据清洗与绘图
% 数据: static_calibration_20261202.csv
%   static_forward : 直行控制指令 drive_cmd 阶跃扫描 (turn_cmd = 0)
%   static_turn    : 转弯控制指令 turn_cmd  阶跃扫描 (drive_cmd = 0)
% 输出:
%   1) 每个 run 的时间历程图 (指令 / 速度 / 角速度 / 位置变化量)
%   2) 静态标定曲线: drive_cmd -> 稳态速度, turn_cmd -> 稳态角速度
%
% 清洗步骤:
%   - 删除关键列含 NaN 的行
%   - 按 ros_time 排序并去除重复/回退时间戳
%   - 仅保留 position_state == POS_STATES 的行 (1 = RTK 固定解)
%   - 速度/角速度野点剔除 (滑动中值 + MAD 门限), 线性插值填补
%   - 位置变化量以每个 run 起点为原点

clear; clc; close all;

%% ---------------- 参数 ----------------
csvFile    = fullfile(fileparts(mfilename('fullpath')), ...
                      'static_calibration_20261202.csv');
POS_STATES = [1 2];  % 时间历程图保留的定位状态 (1=固定解, 2=浮点解)
                     % 注意: 标定曲线只用含固定解的 run
K_MAD      = 5;      % 野点门限 (中值绝对偏差的倍数)
WIN        = 21;     % 滑动中值窗口 (样本数, 20Hz 下约 1s)
SMOOTH_WIN = 11;     % 绘图用平滑窗口
TRANSIENT  = 0.3;    % 每个台阶前 30% 视为瞬态, 统计稳态值时剔除
MIN_SEG_T  = 2.0;    % 台阶最短持续时间 (s)

%% ---------------- 读取 + 清洗 ----------------
T = readtable(csvFile);
T = cleanTable(T, POS_STATES, K_MAD, WIN);

runs = unique(T.run);
fprintf('共 %d 行有效数据, %d 个 run\n', height(T), numel(runs));

%% ---------------- 每个 run 的时间历程 ----------------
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

    if any(Tr.position_state == 1)
        qualStr = 'RTK固定解';
    else
        qualStr = '无固定解(浮点解, 精度差)';
    end

    figure('Name', sprintf('static run %d (%s)', r, modeStr), ...
           'Position', [60 60 1100 750]);
    subplot(4,1,1);
    plot(t, cmd, 'LineWidth', 1); grid on;
    ylabel('控制指令');
    title(sprintf('run %d — %s — %s', r, modeStr, qualStr), 'Interpreter', 'none');

    subplot(4,1,2); hold on; grid on;
    plot(t, Tr.v_forward_mps, Color=[0.7 0.7 0.7]);
    plot(t, movmean(Tr.v_forward_mps, SMOOTH_WIN), 'LineWidth', 1.2);
    ylabel('v (m/s)'); legend('清洗后原始', '平滑', 'Location', 'best');

    subplot(4,1,3); hold on; grid on;
    plot(t, Tr.yaw_rate_degs, Color=[0.7 0.7 0.7]);
    plot(t, movmean(Tr.yaw_rate_degs, SMOOTH_WIN), 'LineWidth', 1.2);
    ylabel('角速度 (deg/s)');

    subplot(4,1,4); hold on; grid on;
    plot(t, dx, 'LineWidth', 1);
    plot(t, dy, 'LineWidth', 1);
    ylabel('\Deltaposition (m)'); xlabel('t (s)');
    legend('\Deltax', '\Deltay', 'Location', 'best');
    sgtitle(sprintf('%s (run %d): %s', modeStr, r, cmdName), 'Interpreter', 'none');
end

%% ---------------- 静态标定曲线 (台阶稳态统计) ----------------
[Fcmd, Fv, FvStd, Fyaw]  = deal([]);   % 直行: cmd, 稳态v, std, 稳态角速度
[Tcmd, Tyaw, TyawStd, Tv] = deal([]);  % 转弯: cmd, 稳态角速度, std, 稳态v

for r = runs.'
    Tr = T(T.run == r, :);
    if ~any(Tr.position_state == 1)
        fprintf('run %d 无 RTK 固定解, 不参与标定曲线 (仅画时间历程)\n', r);
        continue;
    end
    t  = Tr.ros_time - Tr.ros_time(1);
    if contains(Tr.mode{1}, 'forward'), cmd = Tr.drive_cmd; else, cmd = Tr.turn_cmd; end

    segId  = [1; find(diff(cmd) ~= 0) + 1];        % 台阶边界
    segId  = [segId; numel(cmd) + 1];
    for k = 1:numel(segId)-1
        i1 = segId(k); i2 = segId(k+1) - 1;
        if t(i2) - t(i1) < MIN_SEG_T, continue; end
        iSkip = i1 + floor((i2 - i1) * TRANSIENT);  % 去掉瞬态
        idx   = iSkip:i2;
        c     = cmd(i1);
        if contains(Tr.mode{1}, 'forward')
            Fcmd(end+1,1)   = c;
            Fv(end+1,1)     = mean(Tr.v_forward_mps(idx));
            FvStd(end+1,1)  = std(Tr.v_forward_mps(idx));
            Fyaw(end+1,1)   = mean(Tr.yaw_rate_degs(idx));
        else
            Tcmd(end+1,1)    = c;
            Tyaw(end+1,1)    = mean(Tr.yaw_rate_degs(idx));
            TyawStd(end+1,1) = std(Tr.yaw_rate_degs(idx));
            Tv(end+1,1)      = mean(Tr.v_forward_mps(idx));
        end
    end
end

figure('Name', '静态标定曲线', 'Position', [120 120 1100 450]);

subplot(1,2,1); hold on; grid on;
[fCmdU, ~, ic] = unique(Fcmd);
fvMean = accumarray(ic, Fv, [], @mean);
fvStd  = accumarray(ic, Fv, [], @std);
errorbar(fCmdU, fvMean, fvStd, 'o-', 'LineWidth', 1.2, 'CapSize', 8);
plot(Fcmd, Fv, '.', Color=[0.7 0.7 0.7]);
xlabel('直行指令 drive\_cmd'); ylabel('稳态速度 v (m/s)');
title('直行: 指令 \rightarrow 稳态速度');
legend('均值±std', '各台阶样本', 'Location', 'best');

subplot(1,2,2); hold on; grid on;
[tCmdU, ~, ic] = unique(Tcmd);
tyMean = accumarray(ic, Tyaw, [], @mean);
tyStd  = accumarray(ic, Tyaw, [], @std);
errorbar(tCmdU, tyMean, tyStd, 's-', 'LineWidth', 1.2, 'CapSize', 8);
plot(Tcmd, Tyaw, '.', Color=[0.7 0.7 0.7]);
xlabel('转弯指令 turn\_cmd'); ylabel('稳态角速度 (deg/s)');
title('转弯: 指令 \rightarrow 稳态角速度');
legend('均值±std', '各台阶样本', 'Location', 'best');

sgtitle('静态标定 (static\_calibration\_20261202)');

%% ================= 局部函数 =================
function T = cleanTable(T, posStates, kMad, win)
% 通用清洗: 去NaN -> 排序去重 -> 定位状态筛选 -> 野点剔除
    keyCols = {'ros_time','drive_cmd','turn_cmd', ...
               'v_forward_mps','yaw_rate_degs','position_x','position_y'};
    bad = false(height(T),1);
    for c = keyCols
        bad = bad | isnan(T.(c{1}));
    end
    T(bad,:) = [];

    T = sortrows(T, 'ros_time');
    T = T([true; diff(T.ros_time) > 0], :);          % 去掉重复/回退时间戳

    T = T(ismember(T.position_state, posStates), :); % 定位质量筛选

    T.v_forward_mps = despike(T.v_forward_mps, kMad, win);
    T.yaw_rate_degs = despike(T.yaw_rate_degs, kMad, win);
end

function x = despike(x, k, win)
% 滑动中值 + MAD 门限剔除野点, 线性插值填补
    med  = movmedian(x, win);
    dev  = abs(x - med);
    sig  = 1.4826 * movmedian(dev, win);
    thr  = max(k * sig, 1e-6);
    x(dev > thr) = NaN;
    x = fillmissing(x, 'linear', 'EndValues', 'nearest');
end
