% verify_c_model.m  新旧C模型对拍: 旧手写公式 vs 新辨识模型
% 输出对比表, 替换固件后可用同样输入验证
clear; clc;

fprintf('%7s %7s | %10s %10s | %10s %10s | %8s %8s\n', ...
    'v','yaw','old_drv','old_trn','new_drv','new_trn','d_drv%','d_trn%');
vs   = [-0.8 -0.5 -0.2 0 0.2 0.5 0.8 0.9];
yaws = [-40 -20 -5 0 5 20 38 45];
for i = 1:numel(vs)
    for j = 1:numel(yaws)
        v = vs(i); yaw = yaws(j);
        [od, ot] = old_model(v, yaw);
        [nd, nt] = new_model(v, yaw);   % 三支结构与C一致
        nd = max(min(nd,1800),1200); nt = max(min(nt,1830),1170);
        fprintf('%7.2f %7.1f | %10.0f %10.0f | %10.0f %10.0f | %8.1f %8.1f\n', ...
            v, yaw, od, ot, nd, nt, 100*(nd-od)/max(od,1), 100*(nt-ot)/max(ot,1));
    end
end

% ============ 新模型 (与 udp_process_data_model.c 三支结构完全一致) ============
function [d, t] = new_model(v, w)
    U0_D=1500.0; T_MID=1505.0; V_EPS=0.02; W_EPS=0.5;
    if v>-V_EPS && v<V_EPS, v=0; end       % 小信号吸附(与C一致)
    if w>-W_EPS && w<W_EPS, w=0; end
    if v~=0 && w==0
        d = new_drive(v);  t = T_MID;              % 模式1: 纯直行
    elseif v==0 && w~=0
        d = U0_D;  t = new_turn(w, 0.0);           % 模式2: 纯转弯(无耦合)
    elseif v~=0 && w~=0
        d = new_drive(v);  t = new_turn(w, d-U0_D);% 模式3: 耦合
    else
        d = U0_D;  t = T_MID;
    end
end

% ============ 新模型 (与 udp_process_data_model.c 完全一致) ============
function d = new_drive(v)
    F_BP1=1225; F_BP2=1425; F_BP3=1575; F_BP4=1800;
    F_KL=-4.0317e-3; F_KR=-3.9325e-3; F_YL=0.8281; F_YR=-0.8466;
    if v>=F_YL, d=F_BP1;
    elseif v>0, d=F_BP2+v/F_KL;
    elseif v==0, d=1500.0;
    elseif v>F_YR, d=F_BP3+v/F_KR;
    else, d=F_BP4; end
end

function c = new_turn(w, d_tilde)
    T_BP1=1260; T_BP2=1440; T_BP3=1570; T_BP4=1720;
    T_KL=0.22978; T_KR=0.26756; T_YR=38.499; T_YL=-40.378;
    U0_T=1494.9; W_CPL=-1.51912e-4;
    if w>=T_YR, c=T_BP4; return; end
    if w<=T_YL, c=T_BP1; return; end
    if w>0, kT=T_KR; edge=T_BP3; else, kT=T_KL; edge=T_BP2; end
    cc = W_CPL*d_tilde;
    c = (w + kT*edge + cc*U0_T)/(kT+cc);
    if c>T_BP2 && c<T_BP3, c=1505.0; end
end

% ============ 旧公式 (udp_process_data 原实现) ============
function [d,t] = old_model(v, yaw)
    if v~=0 && yaw==0
        if v>0, d=1440-389*v; else, d=1560-394*v; end
        t=1500;
    elseif v==0 && yaw~=0
        d=1500;
        if yaw>0, t=1600+6.38*yaw; else, t=1400+6.38*yaw; end
    elseif v~=0 && yaw~=0
        va=abs(v); ya=abs(yaw);
        if va<=0.05, Dd=0;
        elseif ya<=5, Dd=-543.5*v+24.5;
        elseif ya<=10, Dd=-557.6*v+16.5;
        else, Dd=-594.8*v+2.6; end
        if ya<=2, Dt=0;
        elseif va<=0.05, Dt=9.18*yaw+0.3;
        else, Dt=9.58*yaw+2.9; end
        if v>0, d=1440+Dd; else, d=1560+Dd; end
        if yaw>0, t=1520+Dt; else, t=1480+Dt; end
    else
        d=1500; t=1500;
    end
    d=max(min(d,1800),1200); t=max(min(t,1830),1170);
end
