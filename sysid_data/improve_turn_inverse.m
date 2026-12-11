%% improve_turn_inverse.m
% 转弯逆模型改进实验 (留一run交叉验证, 测试集: dynamic_turn + coupling/152141)
% 对比:
%   A 当前方案: 3抽头, 平滑5点
%   B 更多抽头: 7抽头 (k+3..k-3)
%   C 更强平滑: 3抽头, 平滑11点
%   D 7抽头 + 平滑11点
%   E 精简: 仅 w(k+1),w(k),w(k-1)+const (去掉v特征)

clear; clc;
outDir = fileparts(mfilename('fullpath'));
K_MAD = 5; WIN = 21;
BAD_RUNS = [151655 151719 151944];
CMD_SCALE = 1e4;

Td = readtable(fullfile(outDir, 'dynamic_identification_20261202.csv'));
Td = cleanTable(Td, 1, K_MAD, WIN);
Tc = readtable(fullfile(outDir, 'coupling_identification_20261202.csv'));
Tc = cleanTable(Tc, 1, K_MAD, WIN);
Tc = Tc(~ismember(Tc.run, BAD_RUNS), :);

segs = {Td(Td.run==150123,:), Td(Td.run==150529,:), Tc};
names = {'dyn_fwd','dyn_turn','coupling'};

variants = {
  'A 3抽头/平滑5',   3, 5;
  'B 7抽头/平滑5',   7, 5;
  'C 3抽头/平滑11',  3, 11;
  'D 7抽头/平滑11',  7, 11;
  'E 精简3抽头/平滑5', 3, 5;
};

fprintf('%-18s | %-14s | %-14s | %-14s\n', '方案', 'dyn_fwd(drive)', 'dyn_turn(turn)', 'coupling(d/t)');
for vi = 1:size(variants,1)
    ntap = variants{vi,2}; sm = variants{vi,3};
    simplified = contains(variants{vi,1}, '精简');
    half = (ntap-1)/2;

    % 构造各段特征
    D = struct('X',{},'dT',{},'tT',{});
    for i = 1:3
        T = segs{i};
        v = movmean(T.v_forward_mps, sm);
        w = movmean(T.yaw_rate_degs, sm);
        n = numel(v);
        idx = (half+1):(n-half);
        Xw = zeros(numel(idx), ntap);
        Xv = zeros(numel(idx), ntap);
        for j = 1:ntap
            off = j - half - 1;              % +half .. -half
            Xw(:,j) = w(idx+off);
            Xv(:,j) = v(idx+off);
        end
        if simplified
            D(i).X = [Xw, ones(numel(idx),1)];
        else
            D(i).X = [Xv, Xw, ones(numel(idx),1)];
        end
        D(i).dT = T.drive_cmd(idx) / CMD_SCALE;
        D(i).tT = T.turn_cmd(idx) / CMD_SCALE;
    end

    % 留一run交叉验证
    line = sprintf('%-18s', variants{vi,1});
    for te = 1:3
        trIdx = setdiff(1:3, te);
        Xtr = vertcat(D(trIdx).X);
        bD = Xtr \ vertcat(D(trIdx).dT);
        bT = Xtr \ vertcat(D(trIdx).tT);
        pD = D(te).X * bD;  pT = D(te).X * bT;
        yD = D(te).dT;      yT = D(te).tT;
        r2d = NaN; r2t = NaN;
        if var(yD) > 1e-6, r2d = 1 - sum((yD-pD).^2)/sum((yD-mean(yD)).^2); end
        if var(yT) > 1e-6, r2t = 1 - sum((yT-pT).^2)/sum((yT-mean(yT)).^2); end
        if te < 3
            line = [line sprintf(' | %12.3f   ', max(r2d, r2t))];
        else
            line = [line sprintf(' | %5.2f/%5.2f   ', r2d, r2t)];
        end
    end
    fprintf('%s\n', line);
end

fprintf('\n注: dyn_fwd 只评 drive, dyn_turn 只评 turn (另一通道无激励)\n');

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
