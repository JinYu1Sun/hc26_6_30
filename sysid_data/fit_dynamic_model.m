%% fit_dynamic_model.m
% 在静态双线性增益模型基础上辨识一阶动态:
%   tau_v * dv/dt = K_v(d,t) - v
%   tau_w * dw/dt = K_w(d,t) - w
% 其中 K_v, K_w 为 sysid_models.mat 里的耦合双线性增益 (2输入x2输出)。
%
% 方法: 离散化 v(k+1) = a*v(k) + c*K(d(k),t(k))
%   -> 对 [a, c] 线性最小二乘
%   -> tau = -Ts/ln(a), 增益修正 g = c/(1-a)
% tau 用 dynamic_identification 数据拟合 (单通道激励最干净),
% 然后在 coupling 数据上做自由仿真验证 (两个指令同时变化)。
%
% 稳态反解 (desired_to_cmd) 不受动态项影响: 稳态时 dv/dt=0, 模型退化为 v=K。

clear; clc; close all;
outDir = fileparts(mfilename('fullpath'));
K_MAD = 5; WIN = 21;
BAD_RUNS = [151655 151719 151944];

S = load(fullfile(outDir, 'sysid_models.mat'), 'models');
models = S.models;
cv = models.coupling.cv;   % v = cv(1)+cv(2)d+cv(3)t+cv(4)dt
cw = models.coupling.cw;

Kv = @(d,t) cv(1) + cv(2)*d + cv(3)*t + cv(4)*d.*t;
Kw = @(d,t) cw(1) + cw(2)*d + cw(3)*t + cw(4)*d.*t;

%% ---------------- 1) 用动态数据辨识 tau ----------------
Td = readtable(fullfile(outDir, 'dynamic_identification_20261202.csv'));
Td = cleanTable(Td, 1, K_MAD, WIN);

dyn = struct();
for r = unique(Td.run).'
    Tr = Td(Td.run == r, :);
    Ts = median(diff(Tr.ros_time));
    if contains(Tr.mode{1}, 'forward')
        K = Kv(Tr.drive_cmd, Tr.turn_cmd);  y = Tr.v_forward_mps;  ch = 'v';
    else
        K = Kw(Tr.drive_cmd, Tr.turn_cmd);  y = Tr.yaw_rate_degs;  ch = 'w';
    end
    % 一阶最小二乘: y(k+1) = a*y(k) + c*K(k) + b0
    % (b0 吸收数据集会话偏置, 避免污染 a/tau)
    X = [y(1:end-1), K(1:end-1), ones(numel(y)-1, 1)];
    b = X \ y(2:end);
    a = b(1); c = b(2);
    tau = -Ts / log(a);
    g   = c / (1 - a);
    st  = dynStats(X, y(2:end), Ts, sprintf('%s (run %d)', ch, r));
    % 自由仿真验证
    ysim = simulate1(a, c, K, y(1), b(3));
    resS = y - ysim;                          % 动态模型
    resK = y - K;                             % 静态模型 (直接用K当预测)
    ssTot = sum((y - mean(y)).^2);
    fprintf('   自由仿真: RMSE 动态 %.4g vs 静态 %.4g (降 %.0f%%), R2 动态 %.4f vs 静态 %.4f\n', ...
        sqrt(mean(resS.^2)), sqrt(mean(resK.^2)), ...
        100*(1 - sqrt(mean(resS.^2))/sqrt(mean(resK.^2))), ...
        1 - sum(resS.^2)/ssTot, 1 - sum(resK.^2)/ssTot);
    dyn.(ch) = struct('a', a, 'c', c, 'b0', b(3), 'tau', tau, 'g', g, 'Ts', Ts, ...
                      'stats', st, 'freerunR2', 1 - sum(resS.^2)/ssTot);
end

%% ---------------- 2) 在耦合数据上验证 (双通道同时激励) ----------------
% tau 是物理常数, 直接迁移; 增益 c 和偏置 b0 随工况漂移, 在耦合数据上重标定
% (固定 a, 对 [c, b0] 做最小二乘)
Tc = readtable(fullfile(outDir, 'coupling_identification_20261202.csv'));
Tc = cleanTable(Tc, 1, K_MAD, WIN);
Tc = Tc(~ismember(Tc.run, BAD_RUNS), :);

fprintf('\n===== 耦合数据自由仿真验证 (tau 来自动态数据, c/b0 重标定) =====\n');
Xv = []; yv2 = []; Xw = []; yw2 = [];
for r = unique(Tc.run).'
    Tr = Tc(Tc.run == r, :);
    Kv_ = Kv(Tr.drive_cmd, Tr.turn_cmd);
    Kw_ = Kw(Tr.drive_cmd, Tr.turn_cmd);
    yv = Tr.v_forward_mps; yw = Tr.yaw_rate_degs;
    Xv = [Xv; Kv_(1:end-1), ones(numel(yv)-1,1)];
    yv2 = [yv2; yv(2:end) - dyn.v.a*yv(1:end-1)];
    Xw = [Xw; Kw_(1:end-1), ones(numel(yw)-1,1)];
    yw2 = [yw2; yw(2:end) - dyn.w.a*yw(1:end-1)];
end
bv = Xv \ yv2;  cV = bv(1); b0V = bv(2);  gV = cV / (1 - dyn.v.a);
bw = Xw \ yw2;  cW = bw(1); b0W = bw(2);  gW = cW / (1 - dyn.w.a);
fprintf('耦合数据重标定: g_v=%.3f (b0=%.4f), g_w=%.3f (b0=%.3f)  [动态数据集 g=%.3f/%.3f]\n', ...
    gV, b0V, gW, b0W, dyn.v.g, dyn.w.g);
dyn.v.gCoupling = gV; dyn.v.cCoupling = cV; dyn.v.b0Coupling = b0V;
dyn.w.gCoupling = gW; dyn.w.cCoupling = cW; dyn.w.b0Coupling = b0W;

for r = unique(Tc.run).'
    Tr = Tc(Tc.run == r, :);
    Kv_ = Kv(Tr.drive_cmd, Tr.turn_cmd);
    Kw_ = Kw(Tr.drive_cmd, Tr.turn_cmd);
    vs = simulate1(dyn.v.a, cV, Kv_, Tr.v_forward_mps(1), b0V);
    ws = simulate1(dyn.w.a, cW, Kw_, Tr.yaw_rate_degs(1), b0W);
    fprintf('run %d:\n', r);
    fprintf('   v: 动态RMSE=%.3f  静态RMSE=%.3f  (噪声水平~0.012)\n', ...
        sqrt(mean((Tr.v_forward_mps-vs).^2)), sqrt(mean((Tr.v_forward_mps-Kv_).^2)));
    fprintf('   w: 动态RMSE=%.3f  静态RMSE=%.3f  (噪声水平~1.5)\n', ...
        sqrt(mean((Tr.yaw_rate_degs-ws).^2)), sqrt(mean((Tr.yaw_rate_degs-Kw_).^2)));
end

%% ---------------- 3) 可视化: 动态 vs 静态 ----------------
figure('Name', '动态模型验证', 'Position', [60 60 1150 750]);
iPlot = 1;
for r = unique(Td.run).'
    Tr = Td(Td.run == r, :);
    t = Tr.ros_time - Tr.ros_time(1);
    if contains(Tr.mode{1}, 'forward')
        K = Kv(Tr.drive_cmd, Tr.turn_cmd); y = Tr.v_forward_mps;
        m = dyn.v; ylab = 'v (m/s)';
    else
        K = Kw(Tr.drive_cmd, Tr.turn_cmd); y = Tr.yaw_rate_degs;
        m = dyn.w; ylab = 'w (deg/s)';
    end
    ysim = simulate1(m.a, m.c, K, y(1), m.b0);
    subplot(2,2,iPlot); hold on; grid on;
    plot(t, y, 'Color', [0.6 0.6 0.6]);
    plot(t, K, '--');
    plot(t, ysim, 'LineWidth', 1.2);
    xlabel('t (s)'); ylabel(ylab);
    title(sprintf('%s (tau=%.2fs)', Tr.mode{1}, m.tau), 'Interpreter', 'none');
    legend('实测', '静态模型', '动态模型', 'Location', 'best');
    iPlot = iPlot + 1;

    subplot(2,2,iPlot); hold on; grid on;
    plot(t, y - K, 'Color', [0.8 0.6 0.6]);
    plot(t, y - ysim, 'Color', [0.4 0.6 0.8]);
    yline(0, 'k-');
    xlabel('t (s)'); ylabel('残差');
    title('残差: 静态(红) vs 动态(蓝)');
    iPlot = iPlot + 1;
end
sgtitle('一阶动态模型: 实测 vs 仿真');

%% ---------------- 4) 保存 ----------------
models.dynamic = dyn;
save(fullfile(outDir, 'sysid_models.mat'), 'models');
fprintf('\n动态模型已写入 sysid_models.mat (models.dynamic)\n');
fprintf('完整模型: tau_v=%.3fs, tau_w=%.3fs\n', dyn.v.tau, dyn.w.tau);
fprintf('增益修正: g_v=%.3f, g_w=%.3f (相对耦合数据集增益)\n', dyn.v.g, dyn.w.g);

%% ================= 局部函数 =================
function s = dynStats(X, y, Ts, label)
% 一阶拟合的 OLS 统计 + tau/g 的 delta 方法不确定度
% X = [y(k), K(k), 1], 参数 [a; c; b0]
    [n, p] = size(X);
    b    = X \ y;
    res  = y - X * b;
    dof  = n - p;
    s2   = (res' * res) / dof;
    covb = s2 * inv(X' * X);
    se   = sqrt(diag(covb));
    tval = b ./ se;
    xb   = dof ./ (dof + tval.^2);
    pval = betainc(xb, dof/2, 0.5);
    tcrit = sqrt(dof * (1 / betaincinv(0.05, dof/2, 0.5) - 1));
    ci95 = tcrit * se;

    a = b(1); c = b(2);
    tau = -Ts / log(a);
    g   = c / (1 - a);
    % delta 方法: tau(a), g(a,c) 的不确定度传播
    dtau_da = Ts / (a * log(a)^2);
    se_tau  = abs(dtau_da) * se(1);
    dg = [c/(1-a)^2, 1/(1-a), 0];          % [dg/da, dg/dc, dg/db0]
    se_g = sqrt(dg * covb * dg.');
    tauCI = tcrit * se_tau;  gCI = tcrit * se_g;

    R2    = 1 - sum(res.^2) / sum((y - mean(y)).^2);
    R2adj = 1 - (1 - R2) * (n - 1) / dof;
    rmse  = sqrt(mean(res.^2));

    fprintf('\n----- 动态模型 %s: N=%d, 一步预测R2=%.4f, 调整R2=%.4f, RMSE=%.4g -----\n', ...
        label, n, R2, R2adj, rmse);
    fprintf('%8s %12s %12s %10s %10s   %s\n', '参数', '估计值', 'std误差', 't', 'p', '95%CI');
    nm = {'a','c','b0'};
    for j = 1:p
        fprintf('%8s %12.5f %12.3e %10.1f %10.2e   [%.5f, %.5f]\n', ...
            nm{j}, b(j), se(j), tval(j), pval(j), b(j)-ci95(j), b(j)+ci95(j));
    end
    fprintf('%8s %12.4f %12.4f %10s %10s   [%.4f, %.4f]\n', ...
        'tau(s)', tau, se_tau, '-', '-', tau-tauCI, tau+tauCI);
    fprintf('%8s %12.4f %12.4f %10s %10s   [%.4f, %.4f]\n', ...
        'g', g, se_g, '-', '-', g-gCI, g+gCI);
    fprintf('注: 残差自相关 + v(k)含噪声会使上述std误差偏乐观, 仅供量级参考\n');

    s = struct('beta', b, 'covb', covb, 'se', se, 't', tval, 'p', pval, ...
               'ci95', ci95, 'se_tau', se_tau, 'se_g', se_g, ...
               'R2_onestep', R2, 'R2adj', R2adj, 'rmse_onestep', rmse, 'n', n);
end

function ysim = simulate1(a, c, K, y0, b0)
    if nargin < 5, b0 = 0; end
    n = numel(K);
    ysim = zeros(n, 1);
    ysim(1) = y0;
    for k = 1:n-1
        ysim(k+1) = a * ysim(k) + c * K(k) + b0;
    end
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
