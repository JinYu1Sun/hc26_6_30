function [drive_cmd, turn_cmd] = lvdai_vw_to_cmd(v_des, w_des, modelFile)
% lvdai_vw_to_cmd  履带车 耦合反向模型(锚定分段式): 期望(v,w) -> (drive_cmd, turn_cmd)
%
%   [drive_cmd, turn_cmd] = lvdai_vw_to_cmd(v_des, w_des)
%
%   正向模型 (v2 锚定结构, models.couplingInverse):
%     v = segV(d~) + av1*t~ + av2*d~*t~ + av3     segV=单通道分段标定主体
%     w = segW(t~) + bw1*d~ + bw3*d~*t~ + bw0
%   反向: 牛顿迭代(雅可比用分段斜率) + 死区/饱和截断 + 一次再平衡。
%   d~=drive_cmd-u0d, t~=turn_cmd-u0t。输出原始指令(限幅1000~2000)。

if nargin < 3
    modelFile = fullfile(fileparts(mfilename('fullpath')), 'lvdai_models.mat');
end
S = load(modelFile, 'models');
M = S.models.couplingInverse;
u0d = M.u0.d;  u0t = M.u0.t;

v = v_des(:);  w = w_des(:);
n = max(numel(v), numel(w));
if isscalar(v), v = repmat(v, n, 1); end
if isscalar(w), w = repmat(w, n, 1); end

drive_cmd = zeros(n,1);  turn_cmd = zeros(n,1);
for k = 1:n
    [d, t] = solveInv(M, v(k), w(k));
    d = segClip(d, M.linF);
    t = segClip(t, M.linT);
    % 截断后再平衡一次: 用w方程重解t
    kT = localSlope(M.W, t);
    denom = kT + M.bw(2)*d;
    if abs(denom) > 1e-9
        t = (w(k) - segEval(M.W, t) - M.bw(1)*d - M.bw(3) + kT*t) / denom;
        t = segClip(t, M.linT);
    end
    drive_cmd(k) = d + u0d;
    turn_cmd(k)  = t + u0t;
end
drive_cmd = max(min(drive_cmd, 2000), 1000);
turn_cmd  = max(min(turn_cmd,  2000), 1000);
end

function [d, t] = solveInv(M, v, w)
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

function k = localSlope(f, x)
% 当前点处分段斜率: 线性区返回kL/kR, 其余返回0(平台/死区)
    bpc = f.bp - f.u0;
    if x < bpc(2) && x > bpc(1), k = f.kL;
    elseif x > bpc(3) && x < bpc(4), k = f.kR;
    else, k = 0; end
end

function y = segEval(f, x)
    bpc = f.bp - f.u0;
    y = zeros(size(x));
    y(x<=bpc(1)) = f.yL;  y(x>=bpc(4)) = f.yR;
    mL = x>bpc(1) & x<bpc(2);
    mR = x>bpc(3) & x<bpc(4);
    y(mL) = f.kL*(x(mL)-bpc(2));
    y(mR) = f.kR*(x(mR)-bpc(3));
end

function x = segClip(x, lin)
    if x > lin(3) && x < lin(4), return; end
    if x < lin(2) && x > lin(1), return; end
    if abs(x) <= max(abs(lin(2)), abs(lin(3)))
        x = 0;
    elseif x >= lin(4)
        x = lin(4);
    elseif x <= lin(1)
        x = lin(1);
    end
end
