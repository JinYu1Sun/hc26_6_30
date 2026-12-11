%% compare_inverse_models.m
% 反向建模路线对比:
%   代数逆 (现方案): 正向模型 K,tau 代数反演, 参数来自耦合/动态数据辨识
%   直接逆-线性:     d,t = f(v(k+1),v(k),v(k-1),w(k+1),w(k),w(k-1)) 线性回归
%   直接逆-双线性:   上述 + 交互项 v*w, v^2, w^2
% 验证: 留一run交叉验证 (dynamic_forward / dynamic_turn / coupling x2 轮流做测试集)
% 指标: 反推指令 vs 实际指令的 RMSE / R2

clear; clc;
outDir = fileparts(mfilename('fullpath'));
K_MAD = 5; WIN = 21; SM = 5;
BAD_RUNS = [151655 151719 151944];

S = load(fullfile(outDir, 'sysid_models.mat'), 'models');
cv = S.models.coupling.cv;  cw = S.models.coupling.cw;
dv = S.models.dynamic.v;    dw = S.models.dynamic.w;

%% ---------------- 汇总所有run ----------------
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

% 每段提取特征和目标 (存独立 struct, 不改动表)
D = struct('X',{},'Xb',{},'dT',{},'tT',{},'name',{},'dAlg',{},'tAlg',{});
for i = 1:numel(segs)
    T = segs{i};
    v = movmean(T.v_forward_mps, SM);
    w = movmean(T.yaw_rate_degs, SM);
    n = numel(v);
    % 特征: [v+ v0 v- w+ w0 w- 1]  (k+1, k, k-1), 去掉首尾
    vp = v(3:n); v0 = v(2:n-1); vm = v(1:n-2);
    wp = w(3:n); w0 = w(2:n-1); wm = w(1:n-2);
    D(i).X = [vp v0 vm wp w0 wm ones(n-2,1)];
    D(i).Xb = [D(i).X, vp.*wp, vp.^2, wp.^2];   % 双线性扩展
    D(i).dT = T.drive_cmd(2:n-1);
    D(i).tT = T.turn_cmd(2:n-1);
    D(i).name = sprintf('%s/%d', T.mode{1}, T.run(1));
    % 代数逆基线 (用 v(k),w(k)->v(k+1) 一步关系, 与直接逆同一时刻对齐)
    KvS = (vp - dv.a*v0) / dv.c;      % 用 v(k+1),v(k)
    KwS = (wp - dw.a*w0) / dw.c;
    A2 = [cv(2) cv(3); cw(2) cw(3)];
    cmdHat = A2 \ [KvS - cv(1), KwS - cw(1)]';
    D(i).dAlg = cmdHat(1,:).';
    D(i).tAlg = cmdHat(2,:).';
end

%% ---------------- 留一run交叉验证 ----------------
fprintf('%-24s | %-8s | %-22s | %-22s | %-22s\n', ...
    '测试run', '通道', '代数逆(现方案)', '直接逆-线性', '直接逆-双线性');
allR2 = zeros(3,2);  cnt = 0;
for i = 1:numel(segs)
    trX  = vertcat(D([1:i-1, i+1:end]).X);
    trXb = vertcat(D([1:i-1, i+1:end]).Xb);
    trD  = vertcat(D([1:i-1, i+1:end]).dT);
    trT  = vertcat(D([1:i-1, i+1:end]).tT);
    bD  = trX \ trD;   bT  = trX \ trT;
    bDb = trXb \ trD;  bTb = trXb \ trT;

    for ch = 1:2
        if ch==1, y = D(i).dT; alg = D(i).dAlg; b1 = bD; b2 = bDb; X = D(i).X; Xb = D(i).Xb; chN = 'drive';
        else,     y = D(i).tT; alg = D(i).tAlg; b1 = bT; b2 = bTb; X = D(i).X; Xb = D(i).Xb; chN = 'turn';  end
        if max(abs(y)) < 100, continue; end          % 该run此通道无激励, 跳过
        preds = {alg, X*b1, Xb*b2};
        line = sprintf('%-24s | %-8s', D(i).name, chN);
        for p = 1:3
            res = y - preds{p};
            R2 = 1 - sum(res.^2)/sum((y-mean(y)).^2);
            rm = sqrt(mean(res.^2));
            line = [line sprintf(' | R2=%5.2f RMSE=%6.0f   ', R2, rm)];
            if i > 0, allR2(p,ch) = allR2(p,ch) + R2; end
        end
        fprintf('%s\n', line);
        cnt = cnt + 0;
    end
end

fprintf('\n===== 平均测试R2 (跨所有测试run) =====\n');
nm = {'代数逆', '直接逆-线性', '直接逆-双线性'};
% 重新统计平均
for p = 1:3
    r2d = []; r2t = [];
    for i = 1:numel(segs)
        trX  = vertcat(D([1:i-1, i+1:end]).X);
        trXb = vertcat(D([1:i-1, i+1:end]).Xb);
        trD  = vertcat(D([1:i-1, i+1:end]).dT);
        trT  = vertcat(D([1:i-1, i+1:end]).tT);
        bD  = trX \ trD;  bT  = trX \ trT;
        bDb = trXb \ trD; bTb = trXb \ trT;
        yD = D(i).dT; yT = D(i).tT;
        if p==1, pD = D(i).dAlg; pT = D(i).tAlg;
        elseif p==2, pD = D(i).X*bD;  pT = D(i).X*bT;
        else,        pD = D(i).Xb*bDb; pT = D(i).Xb*bTb; end
        if max(abs(yD)) >= 100
            r2d(end+1) = 1 - sum((yD-pD).^2)/sum((yD-mean(yD)).^2);
        end
        if max(abs(yT)) >= 100
            r2t(end+1) = 1 - sum((yT-pT).^2)/sum((yT-mean(yT)).^2);
        end
    end
    fprintf('%-14s drive: 平均R2=%6.3f (n=%d)   turn: 平均R2=%6.3f (n=%d)\n', ...
        nm{p}, mean(r2d), numel(r2d), mean(r2t), numel(r2t));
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
