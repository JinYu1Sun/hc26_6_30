%% fit_direct_inverse.m
% 最终反向模型 (直接逆, 每通道仅保留统计显著的特征):
%   drive_cmd/1e4 = bD(1)*v(k+1) + bD(2)*v(k) + bD(3)*v(k-1) + bD(4)
%     (v 平滑5点=0.25s, 训练前平滑)
%   turn_cmd/1e4  = bT(1..7)*w(k+3..k-3) + bT(8)
%     (w 平滑11点=0.55s)
% 数据: dynamic_forward + dynamic_turn + coupling/152141
% 目标指令归一化 (÷10000)。训练后存 models.inverseDirect。

clear; clc;
outDir = fileparts(mfilename('fullpath'));
K_MAD = 5; WIN = 21;
BAD_RUNS = [151655 151719 151944];
CMD_SCALE = 1e4;
SM_V = 5;      % v 平滑 (drive 通道)
SM_W = 11;     % w 平滑 (turn 通道)
HALF = 3;      % turn 通道半窗 (7抽头)

%% ---------------- 汇总有效数据 ----------------
segs = {};
Td = readtable(fullfile(outDir, 'dynamic_identification_20261202.csv'));
Td = cleanTable(Td, 1, K_MAD, WIN);
for r = unique(Td.run).'
    segs{end+1} = Td(Td.run == r, :);
end
Tc = readtable(fullfile(outDir, 'coupling_identification_20261202.csv'));
Tc = cleanTable(Tc, 1, K_MAD, WIN);
Tc = Tc(~ismember(Tc.run, BAD_RUNS), :);
for r = unique(Tc.run).'
    segs{end+1} = Tc(Tc.run == r, :);
end

Xd = []; dT_ = []; Xt = []; tT_ = []; segName = {};
segRows = [];
for i = 1:numel(segs)
    T = segs{i};
    v = movmean(T.v_forward_mps, SM_V);
    w = movmean(T.yaw_rate_degs, SM_W);
    n = numel(v);
    idx = (HALF+1):(n-HALF);
    m = numel(idx);
    % drive 特征: v(k+1) v(k) v(k-1) 1
    Xd = [Xd; v(idx+1), v(idx), v(idx-1), ones(m,1)];
    dT_ = [dT_; T.drive_cmd(idx) / CMD_SCALE];
    % turn 特征: w(k+3)...w(k-3) 1
    Xw = zeros(m, 2*HALF+1);
    for j = 1:(2*HALF+1)
        Xw(:,j) = w(idx + (HALF+1-j));
    end
    Xt = [Xt; Xw, ones(m,1)];
    tT_ = [tT_; T.turn_cmd(idx) / CMD_SCALE];
    segName{end+1} = sprintf('%s/%d', T.mode{1}, T.run(1));
    segRows(end+1) = m;
end
fprintf('训练样本: %d (来自: %s)\n', size(Xd,1), strjoin(segName, ', '));

%% ---------------- 拟合 + 统计 ----------------
bD = Xd \ dT_;
bT = Xt \ tT_;

fnD = {'v(k+1)','v(k)','v(k-1)','const'};
fnT = {'w(k+3)','w(k+2)','w(k+1)','w(k)','w(k-1)','w(k-2)','w(k-3)','const'};
sD = olsStats(Xd, dT_, fnD, '最终逆模型 drive_cmd/1e4');
sT = olsStats(Xt, tT_, fnT, '最终逆模型 turn_cmd/1e4');

%% ---------------- 分段指标 ----------------
fprintf('\n===== 分段指标 (训练集) =====\n');
r0 = 1;
for i = 1:numel(segs)
    m = segRows(i);
    Xd_i = Xd(r0:r0+m-1,:); Xt_i = Xt(r0:r0+m-1,:);
    dR = dT_(r0:r0+m-1)*CMD_SCALE; tR = tT_(r0:r0+m-1)*CMD_SCALE;
    dP = Xd_i*bD*CMD_SCALE;        tP = Xt_i*bT*CMD_SCALE;
    if var(dR) > 1
        fprintf('%-24s drive: R2=%6.3f RMSE=%6.0f\n', segName{i}, ...
            1-sum((dR-dP).^2)/sum((dR-mean(dR)).^2), sqrt(mean((dR-dP).^2)));
    end
    if var(tR) > 1
        fprintf('%-24s turn:  R2=%6.3f RMSE=%6.0f\n', segName{i}, ...
            1-sum((tR-tP).^2)/sum((tR-mean(tR)).^2), sqrt(mean((tR-tP).^2)));
    end
    r0 = r0 + m;
end

%% ---------------- 保存 ----------------
S = load(fullfile(outDir, 'sysid_models.mat'), 'models');
models = S.models;
models.inverseDirect = struct( ...
    'bD', bD, 'bT', bT, 'cmdScale', CMD_SCALE, ...
    'featD', 'v(k+1), v(k), v(k-1), 1  (v: m/s, 平滑0.25s)', ...
    'featT', 'w(k+3)...w(k-3), 1  (w: deg/s, 平滑0.55s)', ...
    'smV', SM_V, 'smW', SM_W, 'halfT', HALF, ...
    'trainedOn', strjoin(segName, ', '), 'created', datestr(now), ...
    'fitStats', struct('drive', sD, 'turn', sT));
save(fullfile(outDir, 'sysid_models.mat'), 'models');
fprintf('\n已保存 models.inverseDirect 到 sysid_models.mat\n');

%% ================= 局部函数 =================
function s = olsStats(X, y, names, label)
    [n, p] = size(X);
    sc = sqrt(sum(X.^2)); sc(sc==0) = 1;
    Xn = X ./ sc;
    bn = Xn \ y;
    beta = bn ./ sc.';
    res  = y - X * beta;
    dof  = n - p;
    s2   = (res' * res) / dof;
    covb = s2 * (inv(Xn' * Xn) ./ (sc.' * sc));
    se   = sqrt(diag(covb));
    tval = beta ./ se;
    xb   = dof ./ (dof + tval.^2);
    pval = betainc(xb, dof/2, 0.5);
    tcrit = sqrt(dof * (1 / betaincinv(0.05, dof/2, 0.5) - 1));
    ci95 = tcrit * se;
    R2    = 1 - sum(res.^2) / sum((y - mean(y)).^2);
    R2adj = 1 - (1 - R2) * (n - 1) / dof;
    rmse  = sqrt(mean(res.^2));
    fprintf('\n----- %s: N=%d, R2=%.4f, 调整R2=%.4f, RMSE=%.4g -----\n', ...
        label, n, R2, R2adj, rmse);
    fprintf('%10s %12s %12s %10s %10s   %s\n', '系数', '估计值', 'std误差', 't', 'p', '95%CI');
    for j = 1:p
        sig = ' '; if pval(j) < 0.05, sig = '*'; end
        if pval(j) < 0.01, sig = '**'; end
        fprintf('%10s %12.5f %12.3e %10.2f %10.2e   [%.4f, %.4f] %s\n', ...
            names{j}, beta(j), se(j), tval(j), pval(j), ...
            beta(j)-ci95(j), beta(j)+ci95(j), sig);
    end
    s = struct('beta', beta, 'se', se, 't', tval, 'p', pval, ...
               'ci95', ci95, 'R2', R2, 'R2adj', R2adj, 'rmse', rmse, ...
               'n', n, 'names', {names});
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
