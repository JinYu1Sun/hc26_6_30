function [drive_cmd, turn_cmd] = desired_to_cmd(v_des, w_des, modelFile)
% desired_to_cmd  反向模型: 期望速度/角速度 -> 控制指令
%
%   设定点用法 (稳态):
%     [d, t] = desired_to_cmd(v_des, w_des)      % 标量
%
%   轨迹用法 (轨迹跟踪, 含动态超前补偿):
%     [d, t] = desired_to_cmd(v_vec, w_vec)      % 向量, 中心点为"当前"
%     drive 通道取中心3点 v(k+1),v(k),v(k-1)
%     turn  通道取中心7点 w(k+3)...w(k-3), 不足7点自动端点补齐
%
%   模型 (models.inverseDirect, fit_direct_inverse.m 训练, 数据 20261202):
%     drive_cmd = 1e4 * (bD' * [v(k+1) v(k) v(k-1) 1])
%     turn_cmd  = 1e4 * (bT' * [w(k+3) ... w(k-3) 1])
%     输出限幅到数据覆盖范围。

if nargin < 3
    modelFile = fullfile(fileparts(mfilename('fullpath')), 'sysid_models.mat');
end
S = load(modelFile, 'models');
M = S.models.inverseDirect;

v = v_des(:).'; w = w_des(:).';

% drive: 中心3点, 特征顺序 [v(k+1) v(k) v(k-1) 1]
vc = centerTaps(v, 1);                  % vc = [v(k-1) v(k) v(k+1)]
Xd = [fliplr(vc), 1];
d = M.cmdScale * (Xd * M.bD);

% turn: 中心7点, 特征顺序 [w(k+3) ... w(k-3) 1]
wc = centerTaps(w, M.halfT);            % wc = [w(k-3) ... w(k+3)]
Xt = [fliplr(wc), 1];
t = M.cmdScale * (Xt * M.bT);

dLim = 17681; tLim = 10000;             % 数据覆盖范围
drive_cmd = max(min(d, dLim), -dLim);
turn_cmd  = max(min(t, tLim), -tLim);
end

function taps = centerTaps(x, half)
% 取向量中心点及两侧各 half 个点, 端点不足时复制端值; 返回 [prev..now..next]
    x = x(:).';
    n = numel(x);
    i0 = ceil((n+1)/2);                  % 中心索引
    idx = (i0-half):(i0+half);
    idx = max(1, min(n, idx));           % 端点补齐
    taps = x(idx);
end
