%% validate_dynamic_inverse.m
% 动态逆模型验证:
%   把实测 v(t)/w(t) 当作期望轨迹, 经动态逆反推指令 d_hat(t)/t_hat(t),
%   与当时实际发送的指令对比。反推越接近实际, 动态逆越准。
%
%   动态逆: K* = (y(k+1) - a*y(k)) / c,  再经稳态增益反解出指令
%
% 数据: dynamic_identification (单通道) + coupling (双通道)

clear; clc; close all;
outDir = fileparts(mfilename('fullpath'));
K_MAD = 5; WIN = 21; SM_INV = 5;    % 反演前轻度平滑(5点=0.25s), 抑制微分噪声放大
BAD_RUNS = [151655 151719 151944];

S = load(fullfile(outDir, 'sysid_models.mat'), 'models');
cv = S.models.coupling.cv;  cw = S.models.coupling.cw;
dv = S.models.dynamic.v;    dw = S.models.dynamic.w;

%% ---------------- 1) 单通道: 动态数据 ----------------
Td = readtable(fullfile(outDir, 'dynamic_identification_20261202.csv'));
Td = cleanTable(Td, 1, K_MAD, WIN);

fprintf('===== 动态逆验证: 单通道 =====\n');
for r = unique(Td.run).'
    Tr = Td(Td.run == r, :);
    if contains(Tr.mode{1}, 'forward')
        y = movmean(Tr.v_forward_mps, SM_INV);
        m = dv;  gcoef = cv([2 1]);   % 单通道(turn=0): d = (K*-cv1)/cv2
        ch = 'v -> drive_cmd';
    else
        y = movmean(Tr.yaw_rate_degs, SM_INV);
        m = dw;  gcoef = cw([3 1]);   % 单通道(drive=0): t = (K*-cw1)/cw3
        ch = 'w -> turn_cmd';
    end
    Kstar = (y(2:end) - m.a*y(1:end-1)) / m.c;
    cmdHat = (Kstar - gcoef(2)) / gcoef(1);
    if contains(Tr.mode{1}, 'forward'), cmdReal = Tr.drive_cmd(1:end-1);
    else,                               cmdReal = Tr.turn_cmd(1:end-1);  end
    printInvStats(cmdReal, cmdHat, ch, Tr.mode{1});
end

%% ---------------- 2) 双通道: 耦合数据 ----------------
Tc = readtable(fullfile(outDir, 'coupling_identification_20261202.csv'));
Tc = cleanTable(Tc, 1, K_MAD, WIN);
Tc = Tc(~ismember(Tc.run, BAD_RUNS), :);

fprintf('\n===== 动态逆验证: 耦合双通道 =====\n');
A2 = [cv(2) cv(3); cw(2) cw(3)];      % 线性部分 2x2 (忽略交叉项的解析反演)
for r = unique(Tc.run).'
    Tr = Tc(Tc.run == r, :);
    yv = movmean(Tr.v_forward_mps, SM_INV);
    yw = movmean(Tr.yaw_rate_degs, SM_INV);
    KvStar = (yv(2:end) - dv.a*yv(1:end-1)) / dv.c;
    KwStar = (yw(2:end) - dw.a*yw(1:end-1)) / dw.c;
    rhs = [KvStar - cv(1), KwStar - cw(1)]';      % 2 x N
    cmdHat = A2 \ rhs;                            % 2 x N 解析反解
    printInvStats(Tr.drive_cmd(1:end-1), cmdHat(1,:).', 'drive_cmd', sprintf('coupling run %d', r));
    printInvStats(Tr.turn_cmd(1:end-1),  cmdHat(2,:).', 'turn_cmd',  sprintf('coupling run %d', r));
end

%% ---------------- 3) 可视化 (一个动态run + 一个耦合run) ----------------
figure('Name', '动态逆验证', 'Position', [60 60 1150 700]);

Tr = Td(Td.run == 150123, :);
y = movmean(Tr.v_forward_mps, SM_INV);
Kstar = (y(2:end) - dv.a*y(1:end-1)) / dv.c;
cmdHat = (Kstar - cv(1)) / cv(2);
t = Tr.ros_time(1:end-1) - Tr.ros_time(1);
subplot(2,1,1); hold on; grid on;
plot(t, Tr.drive_cmd(1:end-1), 'LineWidth', 1);
plot(t, cmdHat, 'LineWidth', 0.8);
xlabel('t (s)'); ylabel('drive\_cmd');
title('动态forward: 实际指令 vs 动态逆反推指令');
legend('实际', '反推', 'Location', 'best');

Tr = Tc(Tc.run == 152141, :);
yv = movmean(Tr.v_forward_mps, SM_INV);
yw = movmean(Tr.yaw_rate_degs, SM_INV);
KvStar = (yv(2:end) - dv.a*yv(1:end-1)) / dv.c;
KwStar = (yw(2:end) - dw.a*yw(1:end-1)) / dw.c;
cmdHat = [cv(2) cv(3); cw(2) cw(3)] \ [KvStar - cv(1), KwStar - cw(1)]';
t = Tr.ros_time(1:end-1) - Tr.ros_time(1);
subplot(2,1,2); hold on; grid on;
plot(t, Tr.turn_cmd(1:end-1), 'LineWidth', 1);
plot(t, cmdHat(2,:), 'LineWidth', 0.8);
xlabel('t (s)'); ylabel('turn\_cmd');
title(sprintf('coupling run 152141: 实际转弯指令 vs 反推'));
legend('实际', '反推', 'Location', 'best');

%% ================= 局部函数 =================
function printInvStats(real_, hat, chName, runName)
    real_ = real_(:); hat = hat(:);
    res = real_ - hat;
    rmse = sqrt(mean(res.^2));
    R2 = 1 - sum(res.^2)/sum((real_-mean(real_)).^2);
    cc = corr(real_, hat);
    fprintf('%-22s %-18s RMSE=%8.0f  R2=%6.3f  corr=%.3f  (指令幅值±%d)\n', ...
        runName, chName, rmse, R2, cc, max(abs(real_)));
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
