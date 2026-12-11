%% lvdai_identify_coupling.m
% 履带车 耦合动态 MIMO 系统辨识
%   数据: coupling_identification_20261208.csv (2个run, 双通道同时连续激励)
%   模型 (中心化指令 d~=d-u0d, t~=t-u0t):
%     v(k+1) = av*v(k) + cv1*d~ + cv2*t~ + cv3*d~*t~ + bv0
%     w(k+1) = aw*w(k) + cw1*d~ + cw2*t~ + cw3*d~*t~ + bw0
%   验证: 跨run交叉验证 (runA训练->runB自由仿真, 反之亦然)
%   输出: 图 + lvdai_models.mat (models.coupling, 含统计与指标)

clear; clc; close all;
D = fileparts(mfilename('fullpath'));
K_MAD = 5; WIN = 21;

%% ---------------- 读取 + 清洗 ----------------
T = readtable(fullfile(D,'coupling_identification','coupling_identification_20261208.csv'));
T = cleanTable(T, K_MAD, WIN);
runs = unique(T.run);
fprintf('耦合有效数据: %d 行, %d 个 run\n', height(T), numel(runs));

% 中位: 优先取单通道辨识结果
u0d = 1500; u0t = 1500;
mf = fullfile(D,'lvdai_models.mat');
if isfile(mf)
    S = load(mf,'models');
    if isfield(S.models,'single')
        u0d = S.models.meta.cmdCenter.drive;
        u0t = S.models.meta.cmdCenter.turn;
    end
end
fprintf('使用中位: drive u0=%.1f, turn u0=%.1f\n', u0d, u0t);

%% ---------------- 构造每run设计矩阵 ----------------
R = struct('X',{},'v',{},'w',{},'ts',{});
for i = 1:numel(runs)
    Tr = T(T.run==runs(i),:);
    d  = Tr.drive_cmd - u0d;
    tt = Tr.turn_cmd  - u0t;
    R(i).X = [Tr.v_forward_mps(1:end-1), d(1:end-1), tt(1:end-1), ...
              d(1:end-1).*tt(1:end-1), ones(numel(d)-1,1)];
    R(i).v = Tr.v_forward_mps(2:end);
    R(i).w = Tr.yaw_rate_degs(2:end);
    R(i).ts = median(diff(Tr.ros_time));
end
Ts = R(1).ts;

%% ---------------- 拟合 + 跨run交叉验证 ----------------
fprintf('\n===== 耦合动态模型 (2输入x2输出一阶+双线性) =====\n');
resV = struct(); resW = struct();
for trainIdx = 1:numel(runs)
    te = setdiff(1:numel(runs), trainIdx);
    Xtr = vertcat(R(trainIdx).X);
    bv = Xtr \ vertcat(R(trainIdx).v);
    bw = Xtr \ vertcat(R(trainIdx).w);

    % 统计 (训练集)
    [sv] = stat(Xtr, vertcat(R(trainIdx).v), bv);
    [sw] = stat(Xtr, vertcat(R(trainIdx).w), bw);

    for j = te
        % 一步预测 (测试run)
        pv1 = R(j).X * bv;  pw1 = R(j).X * bw;
        % 自由仿真 (测试run): 只用指令和自己的仿真状态
        vs = freeRun(bv, R(j).X);  ws = freeRun(bw, R(j).X);
        yv = R(j).v;  yw = R(j).w;
        prn = @(y,p) 1-sum((y-p).^2)/sum((y-mean(y)).^2);
        fprintf(['训练run %d -> 测试run %d\n' ...
                 '  v: 一步R2=%.3f  自由仿真R2=%.4f RMSE=%.3f\n' ...
                 '  w: 一步R2=%.3f  自由仿真R2=%.4f RMSE=%.2f\n'], ...
            runs(trainIdx), runs(j), ...
            prn(yv,pv1), prn(yv,vs), sqrt(mean((yv-vs).^2)), ...
            prn(yw,pw1), prn(yw,ws), sqrt(mean((yw-ws).^2)));
        resV.(sprintf('t%d_test%d',trainIdx,j)) = struct('b',bv,'R2free',prn(yv,vs),'rmse',sqrt(mean((yv-vs).^2)));
        resW.(sprintf('t%d_test%d',trainIdx,j)) = struct('b',bw,'R2free',prn(yw,ws),'rmse',sqrt(mean((yw-ws).^2)));
    end
    if trainIdx==1   % 打印一组系数统计
        printCoef('v', sv, bv, Ts);
        printCoef('w', sw, bw, Ts);
    end
end

%% ---------------- 全数据最终拟合 + 保存 ----------------
Xall = vertcat(R.X);  vAll = vertcat(R.v);  wAll = vertcat(R.w);
bv = Xall \ vAll;  bw = Xall \ wAll;
sv = stat(Xall, vAll, bv);  sw = stat(Xall, wAll, bw);

modelsFile = fullfile(D,'lvdai_models.mat');
if isfile(modelsFile), S = load(modelsFile,'models'); models = S.models;
else, models = struct(); end
models.coupling = struct( ...
    'u0', struct('drive',u0d,'turn',u0t), 'Ts', Ts, ...
    'v', struct('a',bv(1),'cD',bv(2),'cT',bv(3),'cDT',bv(4),'b0',bv(5),'tau',-Ts/log(bv(1))), ...
    'w', struct('a',bw(1),'cD',bw(2),'cT',bw(3),'cDT',bw(4),'b0',bw(5),'tau',-Ts/log(bw(1))), ...
    'stats', struct('v',sv,'w',sw));
save(modelsFile,'models');
fprintf('\n最终模型(全数据): v-tau=%.3fs  w-tau=%.3fs\n', -Ts/log(bv(1)), -Ts/log(bw(1)));
fprintf('模型方程: v(k+1)=%.4f*v(k)+%.4e*d~+%.4e*t~+%.4e*d~*t~+%.4f\n', bv);
fprintf('          w(k+1)=%.4f*w(k)+%.4e*d~+%.4e*t~+%.4e*d~*t~+%.4f\n', bw);
fprintf('已保存 models.coupling 到 lvdai_models.mat\n');

%% ---------------- 图: 训练run拟合 + 测试run自由仿真 ----------------
figure('Name','耦合动态模型验证','Position',[60 60 1150 700]);
bv1 = Xall \ vAll; bw1 = Xall \ wAll;
for i = 1:numel(runs)
    Tr = T(T.run==runs(i),:);
    t  = Tr.ros_time - Tr.ros_time(1);
    t  = t(1:end-1);
    vs = freeRun(bv1, R(i).X);  ws = freeRun(bw1, R(i).X);
    subplot(2,2,i*2-1); hold on; grid on;
    plot(t, R(i).v, 'Color',[0.6 0.6 0.6]);
    plot(t, vs, 'LineWidth',1.1);
    xlabel('t (s)'); ylabel('v (m/s)');
    title(sprintf('run %d: v 实测 vs 自由仿真', runs(i)), 'Interpreter','none');
    legend('实测','仿真','Location','best');
    subplot(2,2,i*2); hold on; grid on;
    plot(t, R(i).w, 'Color',[0.6 0.6 0.6]);
    plot(t, ws, 'LineWidth',1.1);
    xlabel('t (s)'); ylabel('w (deg/s)');
    title(sprintf('run %d: w 实测 vs 自由仿真', runs(i)), 'Interpreter','none');
end
sgtitle('履带车 耦合动态模型 (双线性一阶, 全数据拟合)');

%% ================= 局部函数 =================
function ys = freeRun(b, X)
% X = [y(k), d, t, d*t, 1]; 自由仿真: y_s(k+1)=a*y_s(k)+其余项
    n = size(X,1);
    ys = zeros(n,1);
    ys(1) = X(1,1);              % 初值用实测第一点
    for k = 1:n-1
        ys(k+1) = b(1)*ys(k) + b(2)*X(k,2) + b(3)*X(k,3) + b(4)*X(k,4) + b(5);
    end
end

function s = stat(X, y, b)
    n = size(X,1); p = size(X,2);
    res = y - X*b;
    s2 = (res'*res)/(n-p);
    covb = s2*inv(X'*X);
    se = sqrt(diag(covb));
    R2 = 1 - sum(res.^2)/sum((y-mean(y)).^2);
    s = struct('se',se,'R2',R2,'rmse',sqrt(mean(res.^2)),'n',n);
end

function printCoef(nm, s, b, Ts)
    fprintf('\n%s通道系数 (训练run, 一步R2=%.4f, RMSE=%.4g):\n', nm, s.R2, s.rmse);
    nmL = {'a(y)','cD','cT','cDT','b0'};
    for j = 1:5
        fprintf('  %-5s = %12.5e  (se %.2e)\n', nmL{j}, b(j), s.se(j));
    end
    fprintf('  tau  = %.3fs\n', -Ts/log(b(1)));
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
