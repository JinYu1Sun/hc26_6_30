%% analyze_noise_straightness.m
% 基于静态标定数据 (static_calibration_20261202.csv) 的三项分析:
%   1) 传感器测量噪声分布:
%      - 静止时 (指令=0 的台阶): v / 角速度 / 位置抖动
%      - 运动中 (直行台阶稳态段): v 围绕台阶均值的残差
%      - 自转中 (转弯台阶稳态段): 角速度围绕台阶均值的残差
%      输出直方图(叠加正态pdf) + 正态QQ图 + 偏度/峰度
%   2) 直行直线性: 各 drive_cmd 台阶的稳态角速度漂移、横向偏移
%   3) 原地自转的位置偏移: 各 turn_cmd 台阶的轨迹半径、净位移
%
% 只用 RTK 固定解 (position_state==1) 的数据。

clear; clc; close all;

%% ---------------- 参数 ----------------
csvFile    = fullfile(fileparts(mfilename('fullpath')), ...
                      'static_calibration_20261202.csv');
K_MAD      = 5;
WIN        = 21;
TRANSIENT  = 0.3;    % 台阶前 30% 瞬态剔除
MIN_SEG_T  = 2.0;    % 台阶最短时长 (s)

%% ---------------- 读取 + 清洗 (只用固定解) ----------------
T = readtable(csvFile);
T = cleanTable(T, 1, K_MAD, WIN);
fprintf('有效数据 %d 行, %d 个 run\n', height(T), numel(unique(T.run)));

%% ---------------- 台阶提取 ----------------
% 每个台阶记录: 模式/指令/稳态统计/几何量
steps = struct('mode',{},'cmd',{},'vMean',{},'yawMean',{}, ...
               'vResid',{},'yawResid',{},'px',{},'py',{}, ...
               'netDisp',{},'maxRad',{},'latNet',{},'latMax',{},'dur',{});
S = 0;
for r = unique(T.run).'
    Tr = T(T.run == r, :);
    t  = Tr.ros_time - Tr.ros_time(1);
    if contains(Tr.mode{1}, 'forward'), cmd = Tr.drive_cmd; else, cmd = Tr.turn_cmd; end
    segId = [1; find(diff(cmd) ~= 0) + 1; numel(cmd) + 1];
    for k = 1:numel(segId)-1
        i1 = segId(k); i2 = segId(k+1) - 1;
        dur = t(i2) - t(i1);
        if dur < MIN_SEG_T, continue; end
        iSkip = i1 + floor((i2-i1)*TRANSIENT);
        idx = iSkip:i2;                       % 稳态段
        ig  = i1:i2;                          % 全台阶(几何用)

        S = S + 1;
        steps(S).mode = Tr.mode{1};
        steps(S).cmd  = cmd(i1);
        steps(S).vMean   = mean(Tr.v_forward_mps(idx));
        steps(S).yawMean = mean(Tr.yaw_rate_degs(idx));
        steps(S).vResid   = Tr.v_forward_mps(idx) - steps(S).vMean;
        steps(S).yawResid = Tr.yaw_rate_degs(idx) - steps(S).yawMean;
        px = Tr.position_x(ig); py = Tr.position_y(ig);
        steps(S).px = px - px(1); steps(S).py = py - py(1);
        steps(S).netDisp = hypot(steps(S).px(end), steps(S).py(end));
        steps(S).maxRad  = max(hypot(steps(S).px, steps(S).py));
        steps(S).dur = dur;
        % 横向偏移: 对轨迹做主轴拟合, 垂直方向的偏移
        X = [steps(S).px, steps(S).py];
        Xc = X - mean(X);
        [V, D] = eig(cov(Xc));
        [~, imax] = max(diag(D));
        minor = V(:, 3-imax);                 % 小特征值方向 = 横向
        lat = Xc * minor;
        steps(S).latNet = lat(end) - lat(1);
        steps(S).latMax = max(abs(lat));
    end
end
fprintf('共提取 %d 个有效台阶\n', S);

isFwd  = strcmp({steps.mode}, 'static_forward');
isTurn = strcmp({steps.mode}, 'static_turn');
cmdArr = [steps.cmd];
stat   = (cmdArr == 0);                       % 静止台阶 (两个通道都为0)

%% ================ 1) 噪声分布 ================
vStat   = catfield(steps(stat), 'vResid');      % 静止时 v (均值本身~0)
yStat   = catfield(steps(stat), 'yawResid');    % 静止时角速度
pStatX  = catfield(steps(stat), 'px');          % 静止时位置抖动 (相对台阶起点)
pStatY  = catfield(steps(stat), 'py');
vMove   = catfield(steps(isFwd & cmdArr~=0), 'vResid');    % 直行时 v 残差
yTurn   = catfield(steps(isTurn & cmdArr~=0), 'yawResid'); % 自转时角速度残差

data   = {vStat, yStat, vMove, yTurn};
titles = {'静止时 v 噪声 (m/s)', '静止时角速度噪声 (deg/s)', ...
          '直行时 v 残差 (m/s)', '自转时角速度残差 (deg/s)'};

figure('Name', '噪声分布直方图', 'Position', [60 60 1100 700]);
for i = 1:4
    subplot(2,2,i); plotHistNormal(data{i}, titles{i});
end
sgtitle('测量噪声分布 (直方图 + 正态pdf叠加)');

figure('Name', '噪声正态QQ图', 'Position', [100 100 1100 700]);
for i = 1:4
    subplot(2,2,i); plotQQ(data{i}, titles{i});
end
sgtitle('正态QQ图 (点落在红线上=正态分布)');

fprintf('\n===== 噪声统计 =====\n');
for i = 1:4
    printStats(data{i}, titles{i});
end
if ~isempty(pStatX)
    fprintf('静止时位置抖动: std(dx)=%.4f m, std(dy)=%.4f m, 最大半径=%.3f m\n', ...
        std(pStatX), std(pStatY), max(hypot(pStatX, pStatY)));
end

%% ================ 2) 直行直线性 ================
fwd = steps(isFwd & cmdArr~=0);
if ~isempty(fwd)
    fc  = [fwd.cmd];  fyaw = [fwd.yawMean];
    flatN = [fwd.latNet]; flatM = [fwd.latMax]; fdur = [fwd.dur];

    figure('Name', '直行直线性', 'Position', [80 80 1200 400]);

    subplot(1,3,1); hold on; grid on;
    [cu, ~, ic] = unique(fc);
    ym = accumarray(ic, fyaw, [], @mean);
    ys = accumarray(ic, fyaw, [], @std);
    errorbar(cu, ym, ys, 'o-');
    yline(0, 'r--');
    xlabel('drive\_cmd'); ylabel('稳态角速度漂移 (deg/s)');
    title('直行时的角速度漂移 (0=走直线)');

    subplot(1,3,2); hold on; grid on;
    plot(fc, flatN, 'o');
    yline(0, 'r--');
    xlabel('drive\_cmd'); ylabel('横向净偏移 (m)');
    title('台阶结束时的横向偏移');

    subplot(1,3,3); hold on; grid on;
    plot(fc, flatM, 's');
    xlabel('drive\_cmd'); ylabel('最大横向偏移 (m)');
    title('台阶内最大横向偏移');
    sgtitle('直行直线性分析');

    fprintf('\n===== 直行直线性 =====\n');
    fprintf('角速度漂移: 均值 %.3f deg/s, 范围 [%.3f, %.3f]\n', ...
        mean(fyaw), min(fyaw), max(fyaw));
    fprintf('横向净偏移: 均值 %.3f m, 最大 %.3f m\n', mean(flatN), max(abs(flatN)));
    fprintf('按每米行程折算漂移: %.2f deg/m (按平均速度%.2f m/s估计)\n', ...
        mean(abs(fyaw)) / max(mean(abs([fwd.vMean])), eps), mean(abs([fwd.vMean])));
end

%% ================ 3) 自转位置偏移 ================
trn = steps(isTurn & cmdArr~=0);
if ~isempty(trn)
    tc = [trn.cmd]; tR = [trn.maxRad]; tN = [trn.netDisp];

    figure('Name', '自转位置偏移', 'Position', [100 100 1200 400]);

    subplot(1,3,1); hold on; grid on;
    [cu, ~, ic] = unique(tc);
    errorbar(cu, accumarray(ic, tR, [], @mean), accumarray(ic, tR, [], @std), 'o-');
    xlabel('turn\_cmd'); ylabel('轨迹最大半径 (m)');
    title('自转轨迹半径 (0=理想原地自转)');

    subplot(1,3,2); hold on; grid on;
    errorbar(cu, accumarray(ic, tN, [], @mean), accumarray(ic, tN, [], @std), 's-');
    xlabel('turn\_cmd'); ylabel('台阶净位移 (m)');
    title('自转台阶的净位移');

    subplot(1,3,3); hold on; grid on; axis equal;
    showCmds = [2000 6000 10000];
    for sc = showCmds
        for sgn = [1 -1]
            k = find(tc == sc*sgn, 1);
            if ~isempty(k)
                plot(trn(k).px, trn(k).py, '-', 'LineWidth', 1, ...
                    'DisplayName', sprintf('%d', sc*sgn));
                plot(trn(k).px(1), trn(k).py(1), 'k.', 'HandleVisibility', 'off');
            end
        end
    end
    xlabel('\Deltax (m)'); ylabel('\Deltay (m)');
    title('自转轨迹示例 (相对台阶起点)');
    legend('Location', 'best');
    sgtitle('原地自转位置偏移分析');

    fprintf('\n===== 自转位置偏移 =====\n');
    fprintf('轨迹最大半径: 均值 %.3f m, 范围 [%.3f, %.3f]\n', mean(tR), min(tR), max(tR));
    fprintf('净位移: 均值 %.3f m, 最大 %.3f m\n', mean(tN), max(tN));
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

function plotHistNormal(x, ttl)
    x = x(~isnan(x));
    histogram(x, 'Normalization', 'pdf'); hold on; grid on;
    mu = mean(x); sg = std(x);
    xx = linspace(mu-4*sg, mu+4*sg, 200);
    plot(xx, exp(-(xx-mu).^2/(2*sg^2))/(sg*sqrt(2*pi)), 'r-', 'LineWidth', 1.2);
    sk = mean((x-mu).^3)/sg^3; ku = mean((x-mu).^4)/sg^4;
    title(sprintf('%s\nmean=%.3g std=%.3g 偏度=%.2f 峰度=%.2f(正态=3)', ...
        ttl, mu, sg, sk, ku), 'Interpreter', 'none');
end

function plotQQ(x, ttl)
    x = sort(x(~isnan(x))); n = numel(x);
    if n > 5000
        idx = round(linspace(1, n, 5000));
        xs = x(idx); p = (idx-0.5)/n;
    else
        xs = x; p = ((1:n)-0.5)/n;
    end
    z  = sqrt(2)*erfinv(2*p-1);            % 标准正态分位数 (避免依赖工具箱)
    zs = (xs - mean(x)) / std(x);
    plot(z, zs, '.', z, z, 'r-', 'LineWidth', 1); grid on;
    xlabel('理论正态分位数'); ylabel('样本分位数');
    title(ttl, 'Interpreter', 'none');
end

function printStats(x, ttl)
    x = x(~isnan(x));
    mu = mean(x); sg = std(x);
    sk = mean((x-mu).^3)/sg^3; ku = mean((x-mu).^4)/sg^4;
    in2s = mean(abs(x-mu) < 2*sg) * 100;   % 正态应约95.4%
    fprintf('%-28s N=%6d mean=%8.4f std=%7.4f 偏度=%6.2f 峰度=%6.2f ±2σ占比=%.1f%%\n', ...
        ttl, numel(x), mu, sg, sk, ku, in2s);
end

function x = catfield(s, f)
    if isempty(s), x = []; else, x = vertcat(s.(f)); end
end
