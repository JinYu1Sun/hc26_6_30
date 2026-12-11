%% lvdai_identify_coupling_inverse.m
% 履带车 双通道耦合反向模型辨识 (v2: 锚定主体 + 残差耦合)
%
% 模型结构:
%   v = segV(d~) + av2*t~ + av3*d~*t~ + av0
%   w = segW(t~) + bw1*d~ + bw3*d~*t~ + bw0
% 其中 segV/segW 是单通道分段标定主体(死区|线性|饱和, R2~0.99, 高精度锚),
% 耦合系数用线性区"残差"(实测 - 主体预测)回归得到。
% 这样做避开了一个实际问题: coupling数据中 d~与t~强相关(共线),
% 直接2x2拟合会把主增益和耦合增益互相抵消、系数失真;
% 锚定后回归的是残差, 主对角线来自标定, 耦合项小而清晰。
%
% 输出: 系数+统计、跨run交叉验证、正向/反向验证指标、models.couplingInverse

clear; clc; close all;
D = fileparts(mfilename('fullpath'));
K_MAD = 5; WIN = 21; SM = 21;

%% ---------------- 读模型参数 ----------------
S = load(fullfile(D,'lvdai_models.mat'),'models');
u0d = S.models.meta.cmdCenter.drive;
u0t = S.models.meta.cmdCenter.turn;
BPF = S.models.meta.breakpoints.forward;
BPT = S.models.meta.breakpoints.turn;
linF = [BPF(1)-u0d, BPF(2)-u0d, BPF(3)-u0d, BPF(4)-u0d];
linT = [BPT(1)-u0t, BPT(2)-u0t, BPT(3)-u0t, BPT(4)-u0t];
F = S.models.single.forward;
W = S.models.single.turn;
segV = @(d) segEval(F, d);
segW = @(t) segEval(W, t);

%% ---------------- 读coupling数据 ----------------
T = readtable(fullfile(D,'coupling_identification','coupling_identification_20261208.csv'));
T = cleanTable(T, K_MAD, WIN);
runs = unique(T.run);
fprintf('耦合数据: %d 行, %d 个 run\n', height(T), numel(runs));

Dset = struct('d',{},'t',{},'v',{},'w',{},'mLin',{});
for i = 1:numel(runs)
    Tr = T(T.run==runs(i),:);
    d  = movmean(Tr.drive_cmd, SM) - u0d;
    tt = movmean(Tr.turn_cmd,  SM) - u0t;
    Dset(i).d = d;  Dset(i).t = tt;
    Dset(i).v = movmean(Tr.v_forward_mps, SM);
    Dset(i).w = movmean(Tr.yaw_rate_degs, SM);
    dlin = (d>linF(1) & d<linF(2)) | (d>linF(3) & d<linF(4));
    tlin = (tt>linT(1) & tt<linT(2)) | (tt>linT(3) & tt<linT(4));
    Dset(i).mLin = dlin & tlin;
    fprintf('run %d: 线性区样本 %d / %d (%.0f%%)\n', runs(i), nnz(Dset(i).mLin), numel(d), 100*mean(Dset(i).mLin));
end

%% ---------------- 耦合系数拟合 (残差法) ----------------
fprintf('\n===== 耦合系数 (锚定主体 + 线性区残差回归) =====\n');
Xv = []; rv = [];  Xw = []; rw = [];
for i = 1:numel(runs)
    m = Dset(i).mLin;
    Xv = [Xv; Dset(i).t(m), Dset(i).d(m).*Dset(i).t(m), ones(nnz(m),1)];
    rv = [rv; Dset(i).v(m) - segV(Dset(i).d(m))];
    Xw = [Xw; Dset(i).d(m), Dset(i).d(m).*Dset(i).t(m), ones(nnz(m),1)];
    rw = [rw; Dset(i).w(m) - segW(Dset(i).t(m))];
end
av = Xv \ rv;      bw = Xw \ rw;
s_v = olsStats(Xv, rv, av, 'v通道耦合残差', {'t~','d~*t~','const'});
s_w = olsStats(Xw, rw, bw, 'w通道耦合残差', {'d~','d~*t~','const'});

%% ---------------- 跨run交叉验证 ----------------
fprintf('\n----- 跨run交叉验证 (耦合系数) -----\n');
for i = 1:numel(runs)
    te = setdiff(1:numel(runs), i);
    mi = Dset(i).mLin;  mte = Dset(te).mLin;
    r2 = @(y,p) 1-sum((y-p).^2)/sum((y-mean(y)).^2);

    Xtr = [Dset(i).t(mi), Dset(i).d(mi).*Dset(i).t(mi), ones(nnz(mi),1)];
    rtr = Dset(i).v(mi) - segV(Dset(i).d(mi));
    b = Xtr \ rtr;
    pte = [Dset(te).t(mte), Dset(te).d(mte).*Dset(te).t(mte), ones(nnz(mte),1)] * b;
    rte = Dset(te).v(mte) - segV(Dset(te).d(mte));
    out = sprintf('训%d测%d: v残差 R2=%.3f RMSE=%.3f | ', runs(i), runs(te), r2(rte,pte), sqrt(mean((rte-pte).^2)));

    Xtr = [Dset(i).d(mi), Dset(i).d(mi).*Dset(i).t(mi), ones(nnz(mi),1)];
    rtr = Dset(i).w(mi) - segW(Dset(i).t(mi));
    b = Xtr \ rtr;
    ptw = [Dset(te).d(mte), Dset(te).d(mte).*Dset(te).t(mte), ones(nnz(mte),1)] * b;
    rtw = Dset(te).w(mte) - segW(Dset(te).t(mte));
    fprintf('%sw残差 R2=%.3f RMSE=%.2f\n', out, r2(rtw,ptw), sqrt(mean((rtw-ptw).^2)));
end

%% ---------------- 全模型正向验证 (全部样本) ----------------
fprintf('\n===== 正向验证 (分段主体+耦合, 全样本) =====\n');
fwd = struct('v',[],'w',[],'vhat',[],'what',[]);
for i = 1:numel(runs)
    pv = segV(Dset(i).d) + av(1)*Dset(i).t + av(2)*Dset(i).d.*Dset(i).t + av(3);
    pw = segW(Dset(i).t) + bw(1)*Dset(i).d + bw(2)*Dset(i).d.*Dset(i).t + bw(3);
    r2 = @(y,p) 1-sum((y-p).^2)/sum((y-mean(y)).^2);
    fprintf('run %d: v R2=%.3f RMSE=%.3f | w R2=%.3f RMSE=%.2f\n', runs(i), ...
        r2(Dset(i).v,pv), sqrt(mean((Dset(i).v-pv).^2)), ...
        r2(Dset(i).w,pw), sqrt(mean((Dset(i).w-pw).^2)));
    fwd.v = [fwd.v; Dset(i).v];  fwd.vhat = [fwd.vhat; pv];
    fwd.w = [fwd.w; Dset(i).w];  fwd.what = [fwd.what; pw];
end
r2 = @(y,p) 1-sum((y-p).^2)/sum((y-mean(y)).^2);
fprintf('合并: v R2=%.3f RMSE=%.3f | w R2=%.3f RMSE=%.2f\n', ...
    r2(fwd.v,fwd.vhat), sqrt(mean((fwd.v-fwd.vhat).^2)), ...
    r2(fwd.w,fwd.what), sqrt(mean((fwd.w-fwd.what).^2)));

%% ---------------- 反向验证 (v,w)->(d,t) ----------------
fprintf('\n===== 反向验证 (锚定2x2牛顿反解 -> 指令) =====\n');
M = struct('av',av,'bw',bw,'F',F,'W',W,'u0d',u0d,'u0t',u0t,'linF',linF,'linT',linT);
for i = 1:numel(runs)
    m = Dset(i).mLin;
    v = Dset(i).v(m);  w = Dset(i).w(m);
    dd = Dset(i).d(m);  tt = Dset(i).t(m);
    n = numel(v);  dh = zeros(n,1);  th = zeros(n,1);
    for k = 1:n
        [dk, tk] = solveInvAnchored(M, v(k), w(k));
        dh(k) = dk;  th(k) = tk;
    end
    r2 = @(y,p) 1-sum((y-p).^2)/sum((y-mean(y)).^2);
    fprintf('run %d(线性区): drive R2=%.3f RMSE=%.0f | turn R2=%.3f RMSE=%.0f (中心化)\n', ...
        runs(i), r2(dd,dh), sqrt(mean((dd-dh).^2)), r2(tt,th), sqrt(mean((tt-th).^2)));
end

%% ---------------- 保存 ----------------
models = S.models;
models.couplingInverse = struct( ...
    'av', av, 'bw', bw, ...          % av=[t~, d~*t~, const] for v; bw=[d~, d~*t~, const] for w
    'u0', struct('d',u0d,'t',u0t), 'linF', linF, 'linT', linT, 'bpF', BPF, 'bpT', BPT, ...
    'F', F, 'W', W, ...
    'stats', struct('v', s_v, 'w', s_w), 'created', datestr(now));
save(fullfile(D,'lvdai_models.mat'),'models');
fprintf('\n已保存 models.couplingInverse (锚定结构)\n');

%% ---------------- 反向函数演示 ----------------
fprintf('\n===== 反向函数演示 lvdai_vw_to_cmd =====\n');
demo = [0.5 0; 0.5 20; 0 -30; -0.3 10; 0.8 -20];
fprintf('%7s %7s | %10s %10s\n', 'v*', 'w*', 'drive_cmd', 'turn_cmd');
for i = 1:size(demo,1)
    [dc, tc] = lvdai_vw_to_cmd(demo(i,1), demo(i,2));
    fprintf('%7.2f %7.1f | %10.0f %10.0f\n', demo(i,1), demo(i,2), dc, tc);
end

%% ================= 局部函数 =================
function y = segEval(f, x)
% 单通道分段静态模型求值: 平台 | 线性(过死区边) | 死区
    bpc = f.bp - f.u0;
    y = zeros(size(x));
    y(x<=bpc(1)) = f.yL;  y(x>=bpc(4)) = f.yR;
    mL = x>bpc(1) & x<bpc(2);
    mR = x>bpc(3) & x<bpc(4);
    y(mL) = f.kL*(x(mL)-bpc(2));
    y(mR) = f.kR*(x(mR)-bpc(3));
end

function [d, t] = solveInvAnchored(M, v, w)
% 锚定2x2牛顿反解: 雅可比用分段线性区斜率(按v,w符号选左右)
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
        if norm(st) < 1e-9, break; end
        % 限幅防牛顿跳出
        d = max(min(d, 400), -400);  t = max(min(t, 400), -400);
    end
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
    R2a = 1 - (1-R2)*(n-1)/dof;
    fprintf('\n----- %s: N=%d, R2=%.4f, 调整R2=%.4f, RMSE=%.4g -----\n', label, n, R2, R2a, sqrt(mean(res.^2)));
    fprintf('%8s %13s %12s %9s %9s   %s\n', '系数','估计值','std误差','t','p','95%CI');
    for j = 1:p
        sg = ' '; if pval(j)<0.05, sg='*'; end
        if pval(j)<0.01, sg='**'; end
        fprintf('%8s %13.5e %12.2e %9.2f %9.2e   [%.3e, %.3e] %s\n', ...
            names{j}, b(j), se(j), tval(j), pval(j), b(j)-ci95(j), b(j)+ci95(j), sg);
    end
    s = struct('beta',b,'se',se,'t',tval,'p',pval,'ci95',ci95, ...
               'R2',R2,'R2adj',R2a,'rmse',sqrt(mean(res.^2)),'n',n);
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
