%% compare_coupling_models.m
% 耦合模型结构对比: 线性/双线性/含绝对值(负载下垂)/二次/三次
% 评判方式:
%   1) 跨run交叉验证 (151944 <-> 152141): 检验泛化能力, 防止把动态滞后当结构
%   2) 全部数据拟合: 调整R2, RMSE, 各系数p值
%   3) 准稳态子集 (指令变化率小): 分离静态非线性与动态滞后
%
% 数据: coupling_identification_20261202.csv (剔除 run 151655, 151719)

clear; clc; close all;
outDir = fileparts(mfilename('fullpath'));
BAD_RUNS = [151655 151719 151944];
K_MAD = 5; WIN = 21; SM = 21;

%% ---------------- 数据 ----------------
T = readtable(fullfile(outDir, 'coupling_identification_20261202.csv'));
T = cleanTable(T, 1, K_MAD, WIN);
T = T(~ismember(T.run, BAD_RUNS), :);

d  = movmean(T.drive_cmd, SM);
tt = movmean(T.turn_cmd,  SM);
v  = movmean(T.v_forward_mps, SM);
w  = movmean(T.yaw_rate_degs, SM);
runId = T.run;

% 准稳态掩码: 平滑后指令变化率小
ddt = [0; abs(diff(d))]  + [abs(diff(d)); 0];
dtdt = [0; abs(diff(tt))] + [abs(diff(tt)); 0];
qss = ddt < 30 & dtdt < 30;          % 单位/样本 (20Hz下约600单位/s)
fprintf('总样本 %d, 准稳态样本 %d (%.0f%%)\n', numel(v), nnz(qss), 100*mean(qss));

%% ---------------- 候选模型 (特征集) ----------------
% 特征构造函数: f(d,t) -> 设计矩阵列
models = {
  'M0 线性(无交互)',   @(d,t) [d, t];
  'M1 双线性(现用)',   @(d,t) [d, t, d.*t];
  'M2 二次',           @(d,t) [d, t, d.*t, d.^2, t.^2];
  'M3 负载下垂|t|',    @(d,t) [d, t, d.*t, d.*abs(t), abs(t)];
  'M4 二次+下垂',      @(d,t) [d, t, d.*t, d.^2, t.^2, d.*abs(t)];
  'M5 三次',           @(d,t) [d, t, d.*t, d.^2, t.^2, d.^2.*t, d.*t.^2];
};

%% ---------------- 跨run交叉验证 ----------------
runs = unique(runId);
fprintf('\n===== 跨run交叉验证 (训练->测试) =====\n');
fprintf('%-18s | %-22s | %-22s\n', '模型', 'v: testR2 (testRMSE)', 'w: testR2 (testRMSE)');
cvResult = struct();
for m = 1:size(models,1)
    F = models{m,2}(d, tt);
    X = [ones(size(d)), F];
    r2v = []; rmv = []; r2w = []; rmw = [];
    for r = runs.'
        te = runId == r;  tr = ~te;
        bv = X(tr,:) \ v(tr);  bw = X(tr,:) \ w(tr);
        pv = X(te,:)*bv;       pw = X(te,:)*bw;
        r2v(end+1) = 1 - sum((v(te)-pv).^2)/sum((v(te)-mean(v(te))).^2);
        r2w(end+1) = 1 - sum((w(te)-pw).^2)/sum((w(te)-mean(w(te))).^2);
        rmv(end+1) = sqrt(mean((v(te)-pv).^2));
        rmw(end+1) = sqrt(mean((w(te)-pw).^2));
    end
    fprintf('%-18s | %6.3f (%6.3f)      | %6.3f (%6.2f)\n', models{m,1}, ...
        mean(r2v), mean(rmv), mean(r2w), mean(rmw));
    cvResult(m).name = models{m,1};
    cvResult(m).v_testR2 = mean(r2v); cvResult(m).w_testR2 = mean(r2w);
    cvResult(m).v_testRMSE = mean(rmv); cvResult(m).w_testRMSE = mean(rmw);
end

%% ---------------- 准稳态子集对比 (静态结构) ----------------
fprintf('\n===== 准稳态子集 (静态结构对比) =====\n');
fprintf('%-18s | %-22s | %-22s\n', '模型', 'v: R2 (RMSE)', 'w: R2 (RMSE)');
for m = 1:size(models,1)
    F = models{m,2}(d(qss), tt(qss));
    X = [ones(nnz(qss),1), F];
    bv = X \ v(qss); bw = X \ w(qss);
    pv = X*bv; pw = X*bw;
    r2v = 1 - sum((v(qss)-pv).^2)/sum((v(qss)-mean(v(qss))).^2);
    r2w = 1 - sum((w(qss)-pw).^2)/sum((w(qss)-mean(w(qss))).^2);
    fprintf('%-18s | %6.3f (%6.3f)      | %6.3f (%6.2f)\n', models{m,1}, ...
        r2v, sqrt(mean((v(qss)-pv).^2)), r2w, sqrt(mean((w(qss)-pw).^2)));
end

%% ---------------- 最优模型全数据拟合 + 系数显著性 ----------------
% 根据上面的对比选模型 (先跑一遍看结果, 这里默认列出全部模型的全数据指标)
fprintf('\n===== 全数据拟合: 调整R2 / RMSE =====\n');
for m = 1:size(models,1)
    F = models{m,2}(d, tt);
    X = [ones(size(d)), F];
    [n, p] = size(X);
    for ch = 1:2
        if ch==1, y = v; else, y = w; end
        b = X \ y; res = y - X*b;
        R2 = 1 - sum(res.^2)/sum((y-mean(y)).^2);
        R2a = 1 - (1-R2)*(n-1)/(n-p);
        if ch==1
            fprintf('%-18s v: adjR2=%.4f RMSE=%.3f', models{m,1}, R2a, sqrt(mean(res.^2)));
        else
            fprintf('   w: adjR2=%.4f RMSE=%.2f\n', R2a, sqrt(mean(res.^2)));
        end
    end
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
