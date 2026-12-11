function [drive_cmd, turn_cmd] = lvdai_desired_to_cmd(v_des, w_des, modelFile)
% lvdai_desired_to_cmd  履带车 反向模型: 期望速度/角速度 -> 控制指令
%
%   [drive_cmd, turn_cmd] = lvdai_desired_to_cmd(v_des, w_des)
%   v_des : 期望线速度 (m/s, 标量或向量)
%   w_des : 期望角速度 (deg/s, 与 yaw_rate_degs 同号; 缺省则不算turn)
%
%   模型: 分段标定的逆函数 (lvdai_models.mat -> models.single)
%     饱和区 -> 边界指令; 线性区 -> 解直线方程; 死区 -> 中位
%   输出为舵机式原始指令(约1000~2000), 已限幅。

if nargin < 3
    modelFile = fullfile(fileparts(mfilename('fullpath')), 'lvdai_models.mat');
end
S = load(modelFile, 'models');

drive_cmd = invertSeg(S.models.single.forward, v_des(:));
if nargin >= 2 && nargout >= 2
    turn_cmd = invertSeg(S.models.single.turn, w_des(:));
else
    turn_cmd = [];
end
end

function c = invertSeg(f, ydes)
% 分段逆函数: ydes -> cmd
%   |y| >= 平台值:  给对应侧饱和边界指令
%   线性区:         cmd = 死区边 + ydes/k  (k为对应侧斜率)
%   y = 0:          死区中点(中位)
    bp = f.bp;
    yHi = max(f.yL, f.yR);   % 高端平台值(可能在cmd低端, 取决于增益符号)
    yLo = min(f.yL, f.yR);
    c = zeros(size(ydes));
    for i = 1:numel(ydes)
        y = ydes(i);
        if y >= yHi
            c(i) = bp(1);                 % 低端饱和边界
        elseif y > 0
            c(i) = bp(2) + y/f.kL;        % 左侧线性段反解
        elseif y == 0
            c(i) = (bp(2)+bp(3))/2;       % 死区中位
        elseif y > yLo
            c(i) = bp(3) + y/f.kR;        % 右侧线性段反解
        else
            c(i) = bp(4);                 % 高端饱和边界
        end
    end
    c = max(min(c, 2000), 1000);          % 舵机指令物理限幅
end
