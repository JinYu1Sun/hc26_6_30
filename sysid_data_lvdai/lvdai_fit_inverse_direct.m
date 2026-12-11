%% lvdai_fit_inverse_direct.m
% 履带车 直接反向拟合 (v,w) -> (drive_cmd, turn_cmd)
% 与代数逆(lvdai_vw_to_cmd, 正向锚定+牛顿解)对比
%
% 模型: 线性区内  d~ = b1*v + b2*w + b3*v*w + b4
%              t~ = c1*v + c2*w + c3*v*w + c4     (d~=drive-u0d, t~=turn-u0t)
% 用法注意: 训练样本只覆盖线性区; 饱和/死区由截断逻辑兜底。
%
% 输出: 指标对比 + models.inverseDirect 存入 lvdai_models.mat

clear; clc; close all;
D = fileparts(mfilename('fullpath'));
K_MAD = 5; WIN = 21; SM = 21;

S = load(fullfile(D,'lvdai_models.mat'),'models');
u0d = S.models.meta.cmdCenter.drive;
u0t = S.models.meta.cmdCenter.turn;
BPF = S.models.meta.breakpoints.forward;
BPT = S.models.meta.breakpoints.turn;
linF = [BPF(1)-u0d, BPF(2)-u0d, BPF(3)-u0d, BPF(4)-u0d];
linT = [BPT(1)-u0t, BPT(2)-u0t, BPT(3)-u0t, BPT(4)-u0t];

T = readtable(fullfile(D,'coupling_identification','coupling_identification_20261208.csv'));
T = cleanTable(T, K_MAD, WIN);
runs = unique(T.run);

Dset = struct('X',{},'d',{},'t',{});
for i = 1:numel(runs)
    Tr = T(T.run==runs(i),:);
    d  = movmean(Tr.drive_cmd, SM) - u0d;
    tt = movmean(Tr.turn_cmd,  SM) - u0t;
    v  = movmean(Tr.v_forward_mps, SM);
    w  = movmean(Tr.yaw_rate_degs, SM);
    dlin = (d>linF(1) & d<linF(2)) | (d>linF(3) & d<linF(4));
    tlin = (tt>linT(1) & tt<linT(2)) | (tt>linT(3) & tt<linT(4));
    m = dlin & tlin;
    Dset(i).X = [v(m), w(m), v(m).*w(m), ones(nnz(m),1)];
    Dset(i).d = d(m);  Dset(i).t = tt(m);
    fprintf('run %d: 线性区样本 %d\n', runs(i), nnz(m));
end

%% ---------------- 拟合 + 统计 ----------------
fprintf('\n===== 直接反向拟合 (双线性: v,w,v*w -> 指令) =====\n');
Xall = vertcat(Dset.X);  dAll = vertcat(Dset.d);  tAll = vertcat(Dset.t);
bD = Xall \ dAll;  bT = Xall \ tAll;
sD = olsStats(Xall, dAll, bD, 'drive直接逆', {'v','w','v*w','const'});
sT = olsStats(Xall, tAll, bT, 'turn直接逆', {'v','w','v*w','const'});

%% ---------------- 跨run交叉验证 + 与代数逆对比 ----------------
fprintf('\n----- 对比: 直接逆 vs 代数锚定逆 (测试run指令重建 R2/RMSE) -----\n');
M = S.models.couplingInverse;
for i = 1:numel(runs)
    te = setdiff(1:numel(runs), i);
    mtr = Dset(i);  mte = Dset(te);
    bDtr = mtr.X \ mtr.d;  bTtr = mtr.X \ mtr.t;
    pd = mte.X * bDtr;  pt = mte.X * bTtr;
    r2 = @(y,p) 1-sum((y-p).^2)/sum((y-mean(y)).^2);
    fprintf('训%d测%d 直接逆: drive R2=%.3f RMSE=%.0f | turn R2=%.3f RMSE=%.0f\n', ...
        runs(i), runs(te), r2(mte.d,pd), sqrt(mean((mte.d-pd).^2)), ...
        r2(mte.t,pt), sqrt(mean((mte.t-pt).^2)));
    % 代数锚定逆 (合并系数) 在同批测试样本上
    nd = numel(mte.d);  dh = zeros(nd,1);  th = zeros(nd,1);
    vv = mte.X(:,1);  ww = mte.X(:,2);
    for k = 1:nd
        [dk, tk] = solveInvAnchored(M, vv(k), ww(k));
        dh(k) = dk;  th(k) = tk;
    end
    fprintf('         代数逆: drive R2=%.3f RMSE=%.0f | turn R2=%.3f RMSE=%.0f\n', ...
        r2(mte.d,dh), sqrt(mean((mte.d-dh).^2)), r2(mte.t,th), sqrt(mean((mte.t-th).^2)));
end

%% ---------------- 保存 ----------------
models = S.models;
models.inverseDirect = struct('bD',bD,'bT',bT, ...
    'u0',struct('d',u0d,'t',u0t),'linF',linF,'linT',linT, ...
    'bpF',BPF,'bpT',BPT,'stats',struct('drive',sD,'turn',sT),'created',datestr(now));
save(fullfile(D,'lvdai_models.mat'),'models');
fprintf('\n已保存 models.inverseDirect\n');

%% ================= 局部函数 =================
function [d, t] = solveInvAnchored(M, v, w)
    if v >= 0, kF = M.F.kL; else, kF = M.F.kR; end
    if w >= 0, kT = M.W.kR; else, kT = M.W.kL; end
    av = M.av; bw = M.bw;
    d = 0; t = 0;
    for it = 1:8
        fv = segEval(M.F, d) + av(1)*t + av(2)*d*t + av(3) - v;
        fw = segEval(M.W, t) + bw(1)*d + bw(2)*d*t + bw(3) - w;
        J = [kF + av(2)*t,  av(1) + av(2)*d;
             bw(1) + bw(2)*t, kT + bw(2)*d];
        st = J \ [fv; fw];
        d = d - st(1);  t = t - st(2);
        d = max(min(d, 400), -400);  t = max(min(t, 400), -400);
        if norm(st) < 1e-9, break; end
    end
end

function y = segEval(f, x)
    bpc = f.bp - f.u0;
    y = zeros(size(x));
    y(x<=bpc(1)) = f.yL;  y(x>=bpc(4)) = f.yR;
    mL = x>bpc(1) & x<bpc(2);  mR = x>bpc(3) & x<bpc(4);
    y(mL) = f.kL*(x(mL)-bpc(2));  y(mR) = f.kR*(x(mR)-bpc(3));
end

function s = olsStats(X, y, b, label, names)
    [n, p] = size(X);
    sc = sqrt(sum(X.^2)); sc(sc==0) = 1;
    Xn = X ./ sc;
    res  = y - X*b;
    dof  = n - p;
    s2   = (res'*res)/dof;
    covb = s2 * (inv(Xn'*Xn) ./ (sc.' * sc));
    se   = sqrt(diag(covb));
    tval = b ./ se;
    xb   = dof ./ (dof + tval.^2);
    pval = betainc(xb, dof/2, 0.5);
    tcrit = sqrt(dof * (1 / betaincinv(0.05, dof/2, 0.5) - 1));
    ci95 = tcrit * se;
    R2  = 1 - sum(res.^2)/sum((y-mean(y)).^2);
    fprintf('\n----- %s: N=%d, R2=%.4f, RMSE=%.4g -----\n', label, n, R2, sqrt(mean(res.^2)));
    for j = 1:p
        sg = ' '; if pval(j)<0.05, sg='*'; end
        if pval(j)<0.01, sg='**'; end
        fprintf('%6s %13.5e (se %.2e, p %.1e) %s\n', names{j}, b(j), se(j), pval(j), sg);
    end
    s = struct('beta',b,'se',se,'p',pval,'R2',R2,'rmse',sqrt(mean(res.^2)),'n',n);
end

function T = cleanTable(T, kMad, win)
    keyCols = {'ros_time','drive_cmd','turn_cmd','v_forward_mps','yaw_rate_degs'};
    bad = false(height(T),1);
    for c = keyCols
        bad = bad | isnan(T.(c{1}));
    end
    T(bad,:) = [];
    T = sortrows(T,'ros_time');
    T = T([true; diff(T.ros_time)>0], :);
    if any(~isnan(T.position_state))
        T = T(T.position_state==1, :);
    end
    T.v_forward_mps = despike(T.v_forward_mps, kMad, win);
    T.yaw_rate_degs = despike(T.yaw_rate_degs, kMad, win);
end

function x = despike(x, k, win)
    med = movmedian(x, win);
    dev = abs(x - med);
    sig = 1.4826 * movmedian(dev, win);
    thr = max(k*sig, 1e-6);
    x(dev > thr) = NaN;
    x = fillmissing(x, 'linear', 'EndValues', 'nearest');
end
