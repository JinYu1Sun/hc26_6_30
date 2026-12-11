%% fit_cmd_response_models.m
% 建立"控制指令 <-> 车辆运动"的正向/反向模型
%
% 正向模型:
%   A. 静态单通道 (static_calibration):
%      drive_cmd -> v       (分段线性: 死区 + 正/反向斜率)
%      turn_cmd  -> 角速度  (分段线性)
%   B. 耦合双通道 (coupling_identification):
%      (drive_cmd, turn_cmd) -> v       双线性 v = a0 + a1*d + a2*t + a3*d*t
%      (drive_cmd, turn_cmd) -> 角速度  双线性 w = b0 + b1*d + b2*t + b3*d*t
%
% 反向模型:
%   期望 (v_des, w_des) -> (drive_cmd, turn_cmd)
%   用耦合双线性模型做牛顿迭代反解, 保存到 sysid_models.mat,
%   之后用 desired_to_cmd(v_des, w_des) 直接调用。

clear; clc; close all;
outDir = fileparts(mfilename('fullpath'));

K_MAD = 5; WIN = 21;
TRANSIENT = 0.3; MIN_SEG_T = 2.0;

%% ================ A. 静态单通道模型 ================
T = readtable(fullfile(outDir, 'static_calibration_20261202.csv'));
T = cleanTable(T, 1, K_MAD, WIN);

[Fc, Fv, Tc, Tw] = deal([]);
for r = unique(T.run).'
    Tr = T(T.run == r, :);
    if ~any(Tr.position_state == 1), continue; end
    t = Tr.ros_time - Tr.ros_time(1);
    if contains(Tr.mode{1}, 'forward'), cmd = Tr.drive_cmd; else, cmd = Tr.turn_cmd; end
    segId = [1; find(diff(cmd) ~= 0) + 1; numel(cmd) + 1];
    for k = 1:numel(segId)-1
        i1 = segId(k); i2 = segId(k+1) - 1;
        if t(i2) - t(i1) < MIN_SEG_T, continue; end
        idx = (i1 + floor((i2-i1)*TRANSIENT)):i2;
        if contains(Tr.mode{1}, 'forward')
            Fc(end+1,1) = cmd(i1); Fv(end+1,1) = mean(Tr.v_forward_mps(idx));
        else
            Tc(end+1,1) = cmd(i1); Tw(end+1,1) = mean(Tr.yaw_rate_degs(idx));
        end
    end
end

% 每个指令取均值
[fcu, ~, ic] = unique(Fc); fvu = accumarray(ic, Fv, [], @mean);
[tcu, ~, ic] = unique(Tc); twu = accumarray(ic, Tw, [], @mean);

% 死区: 响应绝对值小于阈值的最大指令
V_EPS = 0.02; W_EPS = 0.5;                       % m/s, deg/s
dbF = max(abs(fcu(abs(fvu) < V_EPS)), [], 'omitnan'); if isempty(dbF), dbF = 0; end
dbT = max(abs(tcu(abs(twu) < W_EPS)), [], 'omitnan'); if isempty(dbT), dbT = 0; end

% 分段线性拟合 (死区外, 正/负方向分别拟合 v = k*cmd + b)
statModel = struct();
sel = fcu >  dbF; statModel.vPos = polyfit(fcu(sel), fvu(sel), 1);
                  sVP = olsStats([fcu(sel), ones(nnz(sel),1)], fvu(sel), {'k','b'}, '直行 v 正向');
sel = fcu < -dbF; statModel.vNeg = polyfit(fcu(sel), fvu(sel), 1);
                  sVN = olsStats([fcu(sel), ones(nnz(sel),1)], fvu(sel), {'k','b'}, '直行 v 反向');
sel = tcu >  dbT; statModel.wPos = polyfit(tcu(sel), twu(sel), 1);
                  sWP = olsStats([tcu(sel), ones(nnz(sel),1)], twu(sel), {'k','b'}, '转弯 w 正向');
sel = tcu < -dbT; statModel.wNeg = polyfit(tcu(sel), twu(sel), 1);
                  sWN = olsStats([tcu(sel), ones(nnz(sel),1)], twu(sel), {'k','b'}, '转弯 w 反向');
statModel.deadFwd = dbF; statModel.deadTurn = dbT;
statModel.fitStats = struct('vPos', sVP, 'vNeg', sVN, 'wPos', sWP, 'wNeg', sWN);

fprintf('\n===== 静态单通道模型 =====\n');
fprintf('直行死区 |drive_cmd| <= %.0f\n', dbF);
fprintf('  正向: v = %.4e*cmd + %.4f   (cmd>%.0f)\n', statModel.vPos(1), statModel.vPos(2), dbF);
fprintf('  反向: v = %.4e*cmd + %.4f   (cmd<%.0f)\n', statModel.vNeg(1), statModel.vNeg(2), -dbF);
fprintf('转弯死区 |turn_cmd| <= %.0f\n', dbT);
fprintf('  正向: w = %.4e*cmd + %.4f   (cmd>%.0f)\n', statModel.wPos(1), statModel.wPos(2), dbT);
fprintf('  反向: w = %.4e*cmd + %.4f   (cmd<%.0f)\n', statModel.wNeg(1), statModel.wNeg(2), -dbT);

figure('Name', '静态模型拟合', 'Position', [80 80 1100 420]);
subplot(1,2,1); hold on; grid on;
plot(Fc, Fv, '.', Color=[0.75 0.75 0.75]);
plot(fcu, fvu, 'ko');
xx = linspace(min(fcu), max(fcu), 200);
plot(xx, piecewiseLin(xx, statModel.vPos, statModel.vNeg, dbF), 'r-', 'LineWidth', 1.5);
xlabel('drive\_cmd'); ylabel('v (m/s)'); title('直行: 指令 \rightarrow v (分段线性)');
legend('各台阶', '台阶均值', '拟合', 'Location', 'best');

subplot(1,2,2); hold on; grid on;
plot(Tc, Tw, '.', Color=[0.75 0.75 0.75]);
plot(tcu, twu, 'ko');
xx = linspace(min(tcu), max(tcu), 200);
plot(xx, piecewiseLin(xx, statModel.wPos, statModel.wNeg, dbT), 'r-', 'LineWidth', 1.5);
xlabel('turn\_cmd'); ylabel('角速度 (deg/s)'); title('转弯: 指令 \rightarrow 角速度 (分段线性)');
legend('各台阶', '台阶均值', '拟合', 'Location', 'best');
sgtitle('静态单通道模型');

%% ================ B. 耦合双通道模型 ================
Tc2 = readtable(fullfile(outDir, 'coupling_identification_20261202.csv'));
Tc2 = cleanTable(Tc2, 1, K_MAD, WIN);

% 显式剔除不可用数据段 (用户确认): 151655 速度信号冻结/异常,
% 151719 转弯通道增益符号相反, 151944 用户确认不可用 —— 仅 152141 有效
BAD_RUNS = [151655 151719 151944];
Tc2 = Tc2(~ismember(Tc2.run, BAD_RUNS), :);

% 剩余 run 做相关性诊断 (仅打印, 不再剔除)
SM = 21;                                       % 1s 平滑, 减小动态滞后影响
fprintf('\n===== 耦合数据 run 诊断 (已显式剔除 %s) =====\n', mat2str(BAD_RUNS));
for r = unique(Tc2.run).'
    idx = Tc2.run == r;
    d  = movmean(Tc2.drive_cmd(idx), SM);
    tt = movmean(Tc2.turn_cmd(idx),  SM);
    v  = movmean(Tc2.v_forward_mps(idx), SM);
    w  = movmean(Tc2.yaw_rate_degs(idx), SM);
    fprintf('run %d: corr(drive,v)=%.2f corr(turn,w)=%.2f -> 保留\n', ...
        r, corr(d, v), corr(tt, w));
end

d = movmean(Tc2.drive_cmd, SM);
tt = movmean(Tc2.turn_cmd, SM);
v = movmean(Tc2.v_forward_mps, SM);
w = movmean(Tc2.yaw_rate_degs, SM);

% 双线性最小二乘拟合: [1 d t d.*t]
X  = [ones(size(d)), d, tt, d.*tt];
cv = X \ v;  cw = X \ w;
vp = X * cv; wp = X * cw;
R2v = 1 - sum((v-vp).^2)/sum((v-mean(v)).^2);
R2w = 1 - sum((w-wp).^2)/sum((w-mean(w)).^2);

cNames = {'const','drive','turn','drive*turn'};
sCV = olsStats(X, v, cNames, '耦合 v');
sCW = olsStats(X, w, cNames, '耦合 w');

cplModel = struct('cv', cv, 'cw', cw, ...
    'driveLimit', max(abs(Tc2.drive_cmd)), 'turnLimit', max(abs(Tc2.turn_cmd)), ...
    'fitStats', struct('v', sCV, 'w', sCW));

fprintf('\n===== 耦合双线性模型 (R2: v=%.3f, w=%.3f) =====\n', R2v, R2w);
fprintf('v = %.4e + %.4e*d + %.4e*t + %.4e*d*t\n', cv);
fprintf('w = %.4e + %.4e*d + %.4e*t + %.4e*d*t\n', cw);

% 耦合地图 (分箱均值)
figure('Name', '耦合地图', 'Position', [80 80 1100 420]);
edges = -18000:2000:18000; edgesT = -8000:2000:8000;
subplot(1,2,1);
binmap(d, tt, v, edges, edgesT); 
xlabel('drive\_cmd'); ylabel('turn\_cmd'); title('v (m/s) 耦合地图');
subplot(1,2,2);
binmap(d, tt, w, edges, edgesT);
xlabel('drive\_cmd'); ylabel('turn\_cmd'); title('角速度 (deg/s) 耦合地图');
sgtitle('耦合: (drive\_cmd, turn\_cmd) \rightarrow 响应');

% 拟合优度
figure('Name', '耦合模型拟合优度', 'Position', [120 120 1100 420]);
subplot(1,2,1); hold on; grid on;
plot(v, vp, '.', MarkerSize=3); lims = [min(v) max(v)]; plot(lims, lims, 'r-');
xlabel('实测 v'); ylabel('模型 v'); title(sprintf('v 拟合 R^2=%.3f', R2v));
subplot(1,2,2); hold on; grid on;
plot(w, wp, '.', MarkerSize=3); lims = [min(w) max(w)]; plot(lims, lims, 'r-');
xlabel('实测角速度'); ylabel('模型角速度'); title(sprintf('w 拟合 R^2=%.3f', R2w));
sgtitle('耦合双线性模型: 实测 vs 模型');

%% ================ C. 反向模型 + 保存 ================
models = struct('static', statModel, 'coupling', cplModel, ...
                'created', datestr(now), 'source', 'sysid_data 20261202');
save(fullfile(outDir, 'sysid_models.mat'), 'models');
fprintf('\n模型已保存到 sysid_models.mat\n');

% 反解演示
demo = [0.5 10; 1.0 0; 0 -20; -0.5 15];   % [v_des(m/s), w_des(deg/s)]
fprintf('\n===== 反解演示 (期望 -> 指令) =====\n');
fprintf('%10s %10s | %12s %12s\n', 'v_des', 'w_des', 'drive_cmd', 'turn_cmd');
for i = 1:size(demo,1)
    [dc, tcmd] = desired_to_cmd(demo(i,1), demo(i,2), fullfile(outDir, 'sysid_models.mat'));
    fprintf('%10.2f %10.1f | %12.0f %12.0f\n', demo(i,1), demo(i,2), dc, tcmd);
end

%% ================= 局部函数 =================
function y = piecewiseLin(x, pPos, pNeg, deadband)
    y = zeros(size(x));
    y(x >  deadband) = polyval(pPos, x(x >  deadband));
    y(x < -deadband) = polyval(pNeg, x(x < -deadband));
end

function binmap(d, t, z, ed, et)
    [~, ~, id] = histcounts(d, ed);
    [~, ~, it] = histcounts(t, et);
    M = nan(numel(et)-1, numel(ed)-1);
    for i = 1:numel(ed)-1
        for j = 1:numel(et)-1
            sel = id==i & it==j;
            if any(sel), M(j,i) = mean(z(sel)); end
        end
    end
    imagesc(ed, et, M); set(gca, 'YDir', 'normal'); colorbar; hold on;
    colormap turbo;
end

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

function s = olsStats(X, y, names, label)
% 普通最小二乘统计: 系数/std误差/t/p/95%CI + R2/调整R2/RMSE
    [n, p] = size(X);
    sc = sqrt(sum(X.^2)); sc(sc==0) = 1;    % 列归一化, 避免病态
    Xn = X ./ sc;
    bn = Xn \ y;
    beta = bn ./ sc.';
    res  = y - X * beta;
    dof  = n - p;
    s2   = (res' * res) / dof;
    covb = s2 * (inv(Xn' * Xn) ./ (sc.' * sc));
    se   = sqrt(diag(covb));
    tval = beta ./ se;
    % 双侧 p 值 (t 分布, 用 betainc 计算, 不依赖统计工具箱)
    xb   = dof ./ (dof + tval.^2);
    pval = betainc(xb, dof/2, 0.5);
    tcrit = sqrt(dof * (1 / betaincinv(0.05, dof/2, 0.5) - 1));  % t_{0.975,dof}
    ci95 = tcrit * se;

    ybar = mean(y);
    R2   = 1 - sum(res.^2) / sum((y - ybar).^2);
    R2adj = 1 - (1 - R2) * (n - 1) / dof;
    rmse = sqrt(mean(res.^2));

    fprintf('\n----- %s: N=%d, R2=%.4f, 调整R2=%.4f, RMSE=%.4g -----\n', ...
        label, n, R2, R2adj, rmse);
    fprintf('%12s %14s %12s %10s %10s   %s\n', ...
        '系数', '估计值', 'std误差', 't', 'p', '95%CI');
    for j = 1:p
        sig = ' '; if pval(j) < 0.05, sig = '*'; end
        if pval(j) < 0.01, sig = '**'; end
        fprintf('%12s %14.5e %12.3e %10.2f %10.2e   [%.3e, %.3e] %s\n', ...
            names{j}, beta(j), se(j), tval(j), pval(j), ...
            beta(j)-ci95(j), beta(j)+ci95(j), sig);
    end

    s = struct('beta', beta, 'se', se, 't', tval, 'p', pval, ...
               'ci95', ci95, 'R2', R2, 'R2adj', R2adj, 'rmse', rmse, ...
               'n', n, 'names', {names});
end
