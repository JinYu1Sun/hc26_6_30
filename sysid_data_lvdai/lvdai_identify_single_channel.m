%% lvdai_identify_single_channel.m
% =========================================================================
% 履带车(新平台) 单通道 SISO 系统辨识 (v3: 手动分段点 + 详细注释版)
%
% 流程总览:
%   ① 读CSV -> ② 数据清洗 -> ③ 台阶切段 -> ④ 数据质量门(直行要直/转弯要原地)
%   -> ⑤ 指令零点(中位)估计 -> ⑥ 三段式拟合(手动分段点: 死区|线性|饱和)
%   -> ⑦ 动态时间常数tau -> ⑧ 画图 -> ⑨ 保存模型
%
% 模型结构 (x = cmd - u0 为中心化指令, y = v 或 w):
%   段1 饱和平台:  x <= bp1 或 x >= bp4   y = 平台值(左右独立取均值)
%   段2 线性:      bp1<x<bp2 / bp3<x<bp4  y = k*(x-bp边) 过死区边缘点, 左右斜率独立
%   段3 死区:      bp2 <= x <= bp3        y = 0
%   分段点 bp1<bp2<u0<bp3<bp4 由用户在图上圈选, 见下方参数区
% =========================================================================

clear; clc; close all;               % 清空变量/命令行/关闭旧图, 保证可重复运行

%% ---------------- ① 参数区 ----------------------------------------------
D = fileparts(mfilename('fullpath')); % fileparts取脚本所在目录; mfilename('fullpath')
                                      % 返回脚本完整路径 -> 无论从哪里运行都能找到CSV
K_MAD = 5;                            % 野点门限: 偏离滑动中值超过5倍MAD判为野点
WIN = 21;                             % 滑动窗口(样本数); 采样20Hz -> 21点约1秒
MIN_SEG_T = 1.0;                      % 台阶最短持续时间(s), 短于1s的段丢弃
                                      % (本数据台阶约3.3s, 留足余量)
TRANSIENT = 0.35;                     % 每个台阶前35%视为瞬态(电机爬坡段),
                                      % 统计稳态时剔除; 3.3s*0.35约1.2s > 5*tau

% ---- 数据质量门阈值 ----
W_STRAIGHT = 1.0;    % deg/s 直行台阶允许的最大角速度漂移
                     % 物理含义: 直行时若车在转(漂移>1deg/s), v_forward是"沿航向
                     % 分量", 斜着走会把侧向速度丢掉 -> 增益被低估, 必须剔除
V_INPLACE  = 0.02;   % m/s   转弯台阶允许的最大平移速度
                     % 物理含义: 转弯标定假设"原地自转", 平移大说明假设破缺

% ---- 手动分段点 (从标定图上圈选的4个拐点, 已对齐到最近真实台阶) ----
% 顺序: [左侧饱和起点, 左侧死区边, 右侧死区边, 右侧饱和起点]
% 直行: 圈点(1225,0.8)作饱和起点, (1425,0)作死区边, 右半不变:
BP_F = [1225 1425 1575 1800];
% 转弯图圈点约(1260,-40)(1440,-3)(1570,0)(1725,36) -> 取指令值:
BP_T = [1260 1440 1570 1720];
USE_MANUAL_BP = true;   % true=用你圈的分段点拟合; false=退回自动搜索(对比用)

% ---- 直行线性段用户锚定点 (旧功能: 两点定直线斜率; 现分段点已直接给出, 置false) ----
USER_LINE_F = [1225 0.685; 1425 0.027];   % [cmd v; cmd v]
USE_USER_LINE_F = false;  % true=左线性段严格过这两点; false=分段点间最小二乘

%% ---------------- ② 读取 + 清洗静态数据 ----------------------------------
% readtable: 读CSV为"表"(table)类型, 列名来自首行, 用 T.列名 访问
files = {fullfile(D,'static_calibration','static_calibration_20261207.csv'), ...
         fullfile(D,'static_calibration','static_calibration_20261208.csv')};
T = [];                               % 空表, 用于纵向拼接两天的数据
for i = 1:2
    Ti = readtable(files{i});
    Ti = cleanTable(Ti, K_MAD, WIN);  % 清洗(见文件底部函数)
    T = [T; Ti];                      % 分号;纵向拼接(行叠加), 要求列相同
end
fprintf('静态有效数据: %d 行, %d 个 run\n', height(T), numel(unique(T.run)));
% height(T): 表的行数; unique(T.run): 去重后的run编号(run=每次试验启动时刻HHMMSS)

%% ---------------- ③ 台阶切段 --------------------------------------------
% 思路: 指令列 diff 后非零处就是跳变点 -> 用 find 定位 -> 相邻跳变点之间即一个台阶
% struct 数组 st: 每个元素存一个台阶的(模式, 指令值, v均值, v标准差, w均值, w标准差)
st = struct('mode',{},'cmd',{},'vMean',{},'vStd',{},'wMean',{},'wStd',{});
for r = unique(T_run_helper(T)).'    % unique: 每个run循环一遍
    Tr = T(T.run==r,:);               % 逻辑索引: 只取该run的行(布尔掩码)
    t  = Tr.ros_time - Tr.ros_time(1);% 相对时间, 每个run从0开始
    if contains(Tr.mode{1},'forward') % contains: 字符串包含判断, 区分直行/转弯
        cmd = Tr.drive_cmd;           % 直行run: 扫的是drive_cmd, turn_cmd恒为1500
    else
        cmd = Tr.turn_cmd;            % 转弯run: 扫的是turn_cmd
    end
    segId = [1; find(diff(cmd)~=0)+1; numel(cmd)+1];
    % diff(cmd): 相邻差分, ~=0即指令跳变; +1还原到下标; 首尾补上1和N+1作边界
    for k = 1:numel(segId)-1
        i1 = segId(k); i2 = segId(k+1)-1;      % 台阶的起止下标
        if t(i2)-t(i1) < MIN_SEG_T, continue; end  % 太短的段丢弃
        idx = (i1+floor((i2-i1)*TRANSIENT)):i2;   % 稳态段: 跳过前35%瞬态
        % struct(end+1)=...: 向struct数组追加元素; mean/std: 均值/标准差
        st(end+1) = struct('mode',Tr.mode{1},'cmd',cmd(i1), ...
            'vMean',mean(Tr.v_forward_mps(idx)),'vStd',std(Tr.v_forward_mps(idx)), ...
            'wMean',mean(Tr.yaw_rate_degs(idx)), 'wStd',std(Tr.yaw_rate_degs(idx)));
    end
end
fprintf('提取台阶: %d 个\n', numel(st));
% strcmp: 字符串数组逐元素比较, 返回逻辑数组 -> 直行/转弯台阶掩码
isF = strcmp({st.mode},'static_forward');   % {st.mode}: struct字段拼成cell数组
isT = strcmp({st.mode},'static_turn');

%% ---------------- ④ 数据质量门 --------------------------------------------
% 逻辑: 标定模型的输入输出关系成立有前提 —— 直行时车真的直行, 转弯时车真的原地。
% 用另一通道的稳态响应做"证人": 直行台阶看|w|, 转弯台阶看|v|。
fprintf('\n===== 数据质量检查 =====\n');
wDrift = abs([st(isF).wMean]);                 % 所有直行台阶的角速度漂移
nBadF = nnz(wDrift > W_STRAIGHT);              % nnz: 非零(此处即true)个数
% median/prctile: 中位数/分位数(下方prctile为自写函数, 避免依赖统计工具箱)
fprintf('直行台阶 %d 个: |w漂移| 中位 %.2f, P95 %.2f, >%.1f deg/s(不合格) %d 个 (%.0f%%)\n', ...
    nnz(isF), median(wDrift), prctile(wDrift,95), W_STRAIGHT, nBadF, 100*nBadF/nnz(isF));

vDrift = abs([st(isT).vMean]);
nBadT = nnz(vDrift > V_INPLACE);
fprintf('转弯台阶 %d 个: |v平移| 中位 %.3f, P95 %.3f, >%.2f m/s(不合格) %d 个 (%.0f%%)\n', ...
    nnz(isT), median(vDrift), prctile(vDrift,95), V_INPLACE, nBadT, 100*nBadT/nnz(isT));

okF = isF & abs([st.wMean]) <= W_STRAIGHT;     % 合格直行台阶掩码
okT = isT & abs([st.vMean]) <= V_INPLACE;      % 合格转弯台阶掩码
fprintf('参与拟合: 直行 %d 个, 转弯 %d 个 (不合格的已剔除)\n', nnz(okF), nnz(okT));

%% ---------------- ⑤ 指令零点(中位)估计 -----------------------------------
% 思路: 把台阶按指令排序, 稳态响应符号变化处线性插值, 插到 y=0 的指令即零点。
% 舵机/电调的中位(u0)理论上1500, 这里用数据实证(转弯实测1494.9, 有5.1偏差)。
u0F = zeroCrossing([st(okF).cmd],[st(okF).vMean]);
u0T = zeroCrossing([st(okT).cmd],[st(okT).wMean]);
fprintf('\n中位估计: drive u0=%.1f, turn u0=%.1f\n', u0F, u0T);

%% ---------------- ⑥ 三段式拟合 --------------------------------------------
% 提取合格台阶的(中心化指令, 稳态响应), 列向量; ' 是共轭转置(实数即转置)
xF = [st(okF).cmd]' - u0F;  yF = [st(okF).vMean]';   % 直行
xT = [st(okT).cmd]' - u0T;  yT = [st(okT).wMean]';   % 转弯
wF = [st(okF).wMean]';      vT = [st(okT).vMean]';   % 保留质量门诊断量

if USE_MANUAL_BP
    % --- 用你圈选的4个分段点拟合 (左右斜率/平台独立, 死区归零) ---
    fitF = fitByBreakpoints(xF, yF, BP_F, u0F);
    fitT = fitByBreakpoints(xT, yT, BP_T, u0T);
    fitF.method = '手动分段点';  fitT.method = '手动分段点';
    % 直行左线性段: 改用用户圈的两点直接定线 (斜率+零点), 其余段不变
    if USE_USER_LINE_F
        P1 = USER_LINE_F(1,:);  P2 = USER_LINE_F(2,:);
        kLu = (P2(2)-P1(2)) / (P2(1)-P1(1));     % 两点式斜率
        bp2u = P1(1) - P1(2)/kLu;                % 该线零点 = 死区左边界
        fitF.kL = kLu;
        fitF.bp(2) = bp2u;
        yh = predictBP(fitF, xF);
        fitF.R2 = 1 - sum((yF-yh).^2)/sum((yF-mean(yF)).^2);
        fitF.method = '手动分段点+用户两点定左线性段';
    end
    % 与自动搜索对比, 让你知道手动点损失/ gain 了多少拟合优度
    autoF = fit3seg(xF, yF);  autoT = fit3seg(xT, yT);
    fprintf('\n[对比] 自动搜索: 直行R2=%.4f, 转弯R2=%.4f\n', autoF.R2, autoT.R2);
else
    fitF = fit3seg(xF, yF);   fitF.method = '自动搜索';
    fitT = fit3seg(xT, yT);   fitT.method = '自动搜索';
end
printSegFit('直行 v<-drive', fitF, u0F);
printSegFit('转弯 w<-turn',  fitT, u0T);

%% ---------------- ⑦ 动态时间常数 tau --------------------------------------
% 没有专项动态数据, 用coupling数据(指令连续变化)做单通道一阶ARX回归:
%   y(k+1) = a*y(k) + c*u(k) + b0    (u为中心化指令)
% 离散与连续关系: a = exp(-Ts/tau) -> tau = -Ts/ln(a)
% "\" 是MATLAB最小二乘: X\b 解 min||X*b-y||, 比 inv(X'*X)*X'*y 数值稳定
Tc = readtable(fullfile(D,'coupling_identification','coupling_identification_20261208.csv'));
Tc = cleanTable(Tc, K_MAD, WIN);
Ts = median(diff(Tc.ros_time));       % median(diff): 采样间隔中位数(抗个别抖动)
fprintf('\n===== 动态 (coupling数据, 单通道一阶ARX) =====\n');
dyn = struct();  simLog = struct('run',{},'t',{},'v',{},'vs',{},'w',{},'ws',{});
for r = unique(Tc.run).'
    Tr = Tc(Tc.run==r,:);
    tRel = Tr.ros_time - Tr.ros_time(1);
    for ch = 1:2
        if ch==1, y=Tr.v_forward_mps; u=Tr.drive_cmd-u0F; nm='v';
        else,     y=Tr.yaw_rate_degs; u=Tr.turn_cmd-u0T;  nm='w'; end
        % 构造回归矩阵: 第k行 = [y(k), u(k), 1]  目标 = y(k+1)
        X = [y(1:end-1), u(1:end-1), ones(numel(y)-1,1)];
        b = X \ y(2:end);
        a = b(1);                          % 极点 a in (0,1), 越大惯性越大
        % 自由仿真: 不看实测, 纯递推 y_s(k+1)=a*y_s(k)+c*u(k)+b0, 检验模型自持能力
        ys = zeros(numel(y),1); ys(1)=y(1);
        for k=1:numel(y)-1, ys(k+1)=a*ys(k)+b(2)*u(k)+b(3); end
        resS = y-ys;
        % 对照: 纯静态增益模型 y = (c/(1-a))*u + b0/(1-a)
        resK = y - (b(2)/(1-a))*u - b(3)/(1-a);
        % R2 = 1 - SSE/SST, SST为总方差; R2越接近1模型解释力越强
        ss = sum((y-mean(y)).^2);
        fprintf('run %d %s: tau=%.3fs  自由仿真R2=%.4f (静态增益模型 %.4f)\n', ...
            r, nm, -Ts/log(a), 1-sum(resS.^2)/ss, 1-sum(resK.^2)/ss);
        dyn.(nm) = struct('a',a,'c',b(2),'b0',b(3),'tau',-Ts/log(a),'Ts',Ts);
        % 记录曲线供画图
        j = find([simLog.run]==r, 1);
        if isempty(j)
            simLog(end+1) = struct('run',r,'t',tRel,'v',[],'vs',[],'w',[],'ws',[]);
            j = numel(simLog);
        end
        if ch==1, simLog(j).v = y;  simLog(j).vs = ys;
        else,     simLog(j).w = y;  simLog(j).ws = ys; end
    end
end

% ---- 动态拟合曲线图: 每run两行(v/w), 灰=实测, 红=自由仿真 ----
figure('Name','动态拟合曲线','Position',[60 60 1150 700]);
for j = 1:numel(simLog)
    subplot(2,2,(j-1)*2+1); hold on; grid on;
    plot(simLog(j).t, simLog(j).v, 'Color',[0.6 0.6 0.6]);
    plot(simLog(j).t, simLog(j).vs, 'r', 'LineWidth',1);
    xlabel('t (s)'); ylabel('v (m/s)');
    title(sprintf('run %d: v 实测(灰) vs 仿真(红)', simLog(j).run), 'Interpreter','none');
    subplot(2,2,(j-1)*2+2); hold on; grid on;
    plot(simLog(j).t, simLog(j).w, 'Color',[0.6 0.6 0.6]);
    plot(simLog(j).t, simLog(j).ws, 'r', 'LineWidth',1);
    xlabel('t (s)'); ylabel('w (deg/s)');
    title(sprintf('run %d: w 实测(灰) vs 仿真(红)', simLog(j).run), 'Interpreter','none');
end
sgtitle('动态模型拟合曲线 (一阶ARX自由仿真)');

%% ---------------- ⑧ 画图 --------------------------------------------------
figure('Name','履带车 单通道标定(手动分段点)','Position',[60 60 1150 800]);
subplot(2,1,1); plotSeg(xF,yF,fitF,u0F,'drive\_cmd (原始指令)','v (m/s)','直行');
subplot(2,1,2); plotSeg(xT,yT,fitT,u0T,'turn\_cmd (原始指令)','w (deg/s)','转弯');
sgtitle('履带车 分段标定: 饱和 | 线性 | 死区 (分段点=图上圈选的4点)');

%% ---------------- ⑨ 保存模型 ----------------------------------------------
% struct 嵌套: models.single.forward/turn/dynamic, 一目了然
mf = fullfile(D,'lvdai_models.mat');
if isfile(mf), S=load(mf,'models'); models=S.models; else, models=struct(); end
models.meta = struct('platform','履带车 lvdai','date','20261207-1208', ...
    'cmdCenter',struct('drive',u0F,'turn',u0T), ...
    'breakpoints',struct('forward',BP_F,'turn',BP_T));
models.single = struct('forward',fitF,'turn',fitT,'dynamic',dyn, ...
    'qualityGate',struct('W_STRAIGHT',W_STRAIGHT,'V_INPLACE',V_INPLACE, ...
        'nF_total',nnz(isF),'nF_bad',nBadF,'nT_total',nnz(isT),'nT_bad',nBadT));
save(mf,'models');    % save: 存.mat二进制, load可读回
fprintf('\n已保存 lvdai_models.mat\n');

% ---- 反函数(速度->指令)演示 ----
fprintf('\n===== 反函数演示: 期望速度 -> 指令 =====\n');
demoV = [0.8 0.5 0.2 0 -0.3 -0.9];
for i = 1:numel(demoV)
    [dc, tc] = lvdai_desired_to_cmd(demoV(i), 0);
    fprintf('v*=%5.2f m/s -> drive_cmd=%5.0f ; w*=0 -> turn_cmd=%5.0f\n', demoV(i), dc, tc);
end

%% =========================================================================
%                            局部函数(按调用顺序)
% =========================================================================
function runs = T_run_helper(T), runs = T.run; end  % 仅为兼容旧写法的小工具

function fit = fitByBreakpoints(x, y, bp, u0)
% --- 按4个手动分段点拟合 (bp=[左饱和起点 左死区边 右死区边 右饱和起点], 原始指令) ---
% 注意: x,y 是中心化指令下的数据, 先把 bp 转成中心化再比较
    bpc = bp - u0;                        % 分段点也中心化
    bp1=bpc(1); bp2=bpc(2); bp3=bpc(3); bp4=bpc(4);
    yL = mean(y(x<=bp1));  yR = mean(y(x>=bp4));        % 平台值=段内均值(LS)
    mL = x>bp1 & x<bp2;    mR = x>bp3 & x<bp4;         % 线性段掩码
    % 线性段: y = k*(x-bp边) 是一元LS -> k = sum(x_s*y)/sum(x_s^2)
    % 其中 x_s = x-bp边 是"过边缘点的平移坐标"
    xsL = x(mL)-bp2;  kL = (xsL'*y(mL)) / (xsL'*xsL);
    xsR = x(mR)-bp3;  kR = (xsR'*y(mR)) / (xsR'*xsR);
    % 组装预测
    yh = zeros(size(x));
    yh(x<=bp1) = yL;   yh(x>=bp4) = yR;
    yh(mL) = kL*xsL;   yh(mR) = kR*xsR;
    fit = struct('u0',u0,'bp',bp,'yL',yL,'yR',yR,'kL',kL,'kR',kR, ...
        'sse',sum((y-yh).^2),'R2',1-sum((y-yh).^2)/sum((y-mean(y)).^2));
end

function fit = fit3seg(x, y)
% --- 自动搜索版(对比用): 连续三段 y=clip(k*(|x|-d1)*sign, yLo, yHi) ---
% d1网格 x 饱和分位网格 -> SSE最小者胜。见v2版说明。
    ax = abs(x);  xmax = max(ax);
    best = struct('sse',inf);
    for d1 = 0:5:min(300, 0.5*xmax)
        xs = sign(x).*max(ax-d1, 0);
        if nnz(xs>0) < 5, continue; end
        k = (xs'*y) / (xs'*xs);
        for qSat = 0.75:0.05:0.9
            dSat = quantile(ax, qSat);
            ysatP = mean(y(x>dSat));  ysatN = mean(y(x<-dSat));
            if isempty(ysatP) || isempty(ysatN), continue; end
            yLo = min(ysatP,ysatN);  yHi = max(ysatP,ysatN);
            yh = min(max(k*xs, yLo), yHi);
            if sum((y-yh).^2) < best.sse
                best = struct('d1',d1,'k',k,'ysatP',ysatP,'ysatN',ysatN,'sse',sum((y-yh).^2));
            end
        end
    end
    fit = best;
    fit.d2P = fit.d1 + abs(fit.ysatP)/abs(fit.k);
    fit.d2N = fit.d1 + abs(fit.ysatN)/abs(fit.k);
    fit.R2 = 1 - best.sse/sum((y-mean(y)).^2);
end

function printSegFit(name, f, u0)
% 按拟合方式分别打印参数
    fprintf('\n%s: u0=%.1f [%s]\n', name, u0, f.method);
    if isfield(f,'bp')
        fprintf('  饱和平台: x<=%.0f -> y=%.4f ;  x>=%.0f -> y=%.4f\n', ...
            f.bp(1), f.yL, f.bp(4), f.yR);
        fprintf('  线性: [%.0f,%.0f] kL=%.4e ; [%.0f,%.0f] kR=%.4e\n', ...
            f.bp(1), f.bp(2), f.kL, f.bp(3), f.bp(4), f.kR);
        fprintf('  死区: [%.0f, %.0f] -> y=0\n', f.bp(2), f.bp(3));
    else
        fprintf('  死区: |x|<=%.0f, 线性 k=%.4e, 饱和 %.4f/%.4f\n', ...
            f.d1, f.k, f.ysatP, f.ysatN);
    end
    fprintf('  模型R2 = %.4f\n', f.R2);
end

function yh = predictBP(f, x)
% 分段模型预测 (x为中心化指令): 平台 / 线性(过死区边) / 死区0
    bpc = f.bp - f.u0;
    yh = zeros(size(x));
    yh(x<=bpc(1)) = f.yL;  yh(x>=bpc(4)) = f.yR;
    mL = x>bpc(1) & x<bpc(2);  mR = x>bpc(3) & x<bpc(4);
    yh(mL) = f.kL*(x(mL)-bpc(2));
    yh(mR) = f.kR*(x(mR)-bpc(3));
end

function plotSeg(x, y, f, u0, xlab, ylab, ttl)
% 画图: 数据点 + 分段模型折线 + 边界参考线
    hold on; grid on;                       % hold on: 多组线画在同一坐标轴
    plot(x+u0, y, 'ko');                    % 'ko': 黑色圆圈
    xf = linspace(min(x), max(x), 600);
    yf = predictBP(f, xf);
    plot(xf+u0, yf, 'r-', 'LineWidth',1.6);
    xline(f.bp(1),'--'); xline(f.bp(2),'--');
    xline(f.bp(3),'--'); xline(f.bp(4),'--');
    xlabel(xlab); ylabel(ylab); title(ttl);
    legend('台阶稳态均值','分段模型','分段边界','Location','best');
end

function u0 = zeroCrossing(cmd, y)
% 零点估计: (指令, 响应) 按指令排序后, 在响应符号变化处线性插值 y=0 的指令
    [c, idx] = sort(cmd);  v = y(idx);     % sort默认升序, [值,原下标]
    u0 = [];
    for i = 1:numel(c)-1
        if v(i)==0, u0(end+1)=c(i);
        elseif v(i)*v(i+1) < 0              % 符号变化 -> 两点间必有零点
            % 线性插值: 零点位置 = c(i) + 间距 * |v(i)|/(|v(i)|+|v(i+1)|)
            u0(end+1) = c(i) + (c(i+1)-c(i))*abs(v(i))/(abs(v(i))+abs(v(i+1)));
        end
    end
    if isempty(u0), [~,mi]=min(abs(v)); u0=c(mi);   % 无过零则取最接近零响应处
    else, u0=median(u0);                            % 多个过零取中位数(抗异常)
    end
end

function p = prctile(v, q)
% 百分位数(自写, 不依赖统计工具箱): 排序后按下标取
    v = sort(v(:));  n = numel(v);
    p = v(max(1, min(n, round(n*q/100))));
end

function q = quantile(v, p)
    v = sort(v(:));  n = numel(v);
    q = v(max(1, min(n, ceil(n*p))));
end

function T = cleanTable(T, kMad, win)
% 清洗四步: 去NaN -> 排序去重 -> 定位质量过滤 -> 野点剔除
% 新平台无定位列(position全空), 故只检查核心列, 且position_state全空时不过滤
    keyCols = {'ros_time','drive_cmd','turn_cmd','v_forward_mps','yaw_rate_degs'};
    bad = false(height(T),1);              % false: 全0逻辑列; height: 行数
    for c = keyCols
        bad = bad | isnan(T.(c{1}));       % |: 逻辑或, 任一站缺失即标记
    end
    T(bad,:) = [];                          % 逻辑索引删行
    T = sortrows(T,'ros_time');            % 按时间戳升序
    T = T([true; diff(T.ros_time)>0], :);  % diff>0: 删重复/回退时间戳
    if any(~isnan(T.position_state))       % 该列有有效值才过滤
        T = T(T.position_state==1, :);     % 1 = RTK固定解
    end
    T.v_forward_mps = despike(T.v_forward_mps, kMad, win);
    T.yaw_rate_degs = despike(T.yaw_rate_degs, kMad, win);
end

function x = despike(x, k, win)
% 野点剔除: 滑动中值定基准, MAD(中值绝对偏差)定门限, 超限置NaN后线性插补
    med = movmedian(x, win);       % movmedian: 滑动窗口中值(基准线)
    dev = abs(x - med);            % 每点偏离基准多少
    sig = 1.4826 * movmedian(dev, win);  % MAD换算等效std(正态分布因子1.4826)
    thr = max(k*sig, 1e-6);        % 门限=5倍等效std; max防全零时除零
    x(dev > thr) = NaN;            % 判野点 -> 挖洞
    x = fillmissing(x, 'linear', 'EndValues', 'nearest');
    % fillmissing: 线性插值补洞; 端点用最近值(线性外推会发散)
end
