#pragma once
#include <iostream>
#include <mutex>
#include <deque>
#include <ros/ros.h>
#include <atomic>
#include <vector>
#include <cmath>
#include <limits>
#include "std_msgs/Bool.h"
#include "std_msgs/UInt8.h"
#include "std_msgs/UInt16.h"
#include "std_msgs/String.h"
#include "util/Position.h"
#include "util/LocalPath.h"
#include "pure_pursuit/TurnCompleted.h"
#include "mower_msgs/VehicleCmd.h"


struct waypoint
{
	float global_x; // 全局坐标系下的x坐标
	float global_y;
	float global_yaw;
	float local_x;	// 小车坐标系下的x坐标
	float local_y;
	float local_yaw;
	int gear;
	float speed;
	bool operator==(const waypoint& other) const
	{
		return global_x == other.global_x && global_y == other.global_y && global_yaw == other.global_yaw && 
		local_x == other.local_x && local_y == other.local_y && local_yaw == other.local_yaw &&
		gear == other.gear && speed == other.speed;
	}
};

typedef struct
{
	double linear;
	double angular;
}Twist;

enum class RunStateValue : uint8_t {
	Stop,
	Follow,
	Turn,
	Reverse
};

class PurePursuit
{
public:
	PurePursuit(const ros::NodeHandle &nh);
private:
	ros::NodeHandle nh_;
	std::atomic<RunStateValue> running_state_;

	util::Position car_position_;    //  小车实时位置
	util::Position last_car_position_;    //  小车实时位置
	ros::Time last_pos_time_;        // 小车实时位置最新时间
	
	std::mutex local_path_mutex_;
	util::LocalPath last_local_path_;   // 最新局部路径
	ros::Time last_local_path_time_;
	ros::Time path_finish_wait_start_;
	bool should_drop_waypoint_published_;
	
	std::mutex local_waypoints_mutex_;
	std::vector<waypoint> local_waypoints_; // 局部路径转换到小车坐标系下

	std::mutex turn_completed_mutex_;
	std::deque<waypoint> turn_completed_points_;  // 小车完成转弯的点
	uint turn_count_; // 转弯的次数
	uint follow_count_;
	uint stop_count;
	float min_lookahead_distance_;
	waypoint lookahead_waypoint_;	// 预瞄点
	waypoint last_lookahead_waypoint_;	//
	float lookahead_distance_;	// 预瞄距离
	uint PC_or_Remote_; // 0: PC, 1: Remote
	uint gcj_full_;
	uint cuting_start_;

	float last_lookahead_distance_;   // 期望速度
	float turn_approach_distance_;   // 接近转弯点开始衰减转向的距离（MPC 用）
	float min_turn_scale_;   // 转向衰减的最小比例（MPC 用）
	int lookahead_index_;	// 预瞄点索引（MPC 用）
	int last_nearest_index_;	// 上周期最近路径点索引，作为本周期搜索窗口中心（MPC 用）
	ros::Subscriber sub_position_;
	ros::Subscriber sub_local_path_;
	ros::Subscriber sub_stop_signal_;
	ros::Subscriber sub_avoid_state_;
	ros::Subscriber sub_outboundary_;
	ros::Subscriber sub_signal_;
	ros::Subscriber sub_PC_or_Remote_;
	ros::Subscriber sub_gcj_full_;
	ros::Subscriber vehicle_cmd_sub_;

	ros::Publisher pub_command_;    // 发送控制指令
	ros::Publisher pub_should_drop_waypoint_;
	ros::ServiceServer turn_completed_srv_;

	float v_min_;   // 最小速度
	float v_max_;   // 最大速度（MPC 用）
	float w_max_;   // 最大角速度
	float regulated_min_radius_; // 用于限制和速度从而调节角速度，防止角速度过大
	std::atomic<bool> low_speed_flag_;   // 低速模式
	float low_speed_;   // 低速模式下的速度

	std::mutex avoid_state_mutex_;
	uint8_t avoid_state_;   // 避障状态

	std::atomic<bool> stop_car_; // 是否订阅到停车信号

	std::mutex outboundary_mutex_;
	bool outboundary_flag_; // 是否超出边界

	std::mutex mover_mutex_;
	int mover_bool_cfg_; // 割盘开关控制
	int mower_height_cfg_; // 割盘高度控制

	std::atomic<bool> escape_flag_; // 脱困中：刀盘升最高，脱困指令带最高位 11
	std::mutex height_fb_mutex_;
	int deck_height_fb_; // /vehicle/mower_height_to_app 反馈值（2~11，11 为最高），-1 表示未收到
	ros::Subscriber sub_height_fb_;

	void positionCallback(const util::PositionConstPtr &msg_carposition);
	void localPathCallback(const util::LocalPathConstPtr &msg_planning_result);
	void stopSignalCallback(const std_msgs::BoolConstPtr &msg_stop_signal);
	void avoidstateCallback(const std_msgs::UInt8ConstPtr &avoid_msg);
	void OutBoundaryCallBack(const std_msgs::BoolConstPtr &outboundary_msg);
	void signalCallback(const std_msgs::StringConstPtr &signal_msg);
	void PC_or_RemoteCallback(const std_msgs::UInt16ConstPtr &PC_or_Remote_msg);
	void gcj_fullCallback(const std_msgs::UInt8ConstPtr &gcj_full_msg);
	void vehicleCmdCallback(const mower_msgs::VehicleCmd::ConstPtr &msg);
	bool turnCompletedCallback(pure_pursuit::TurnCompleted::Request &req, pure_pursuit::TurnCompleted::Response &res);

	int findNearestPoint(const std::vector<waypoint> &local_waypoints);   // 找最近点索引
	waypoint calculateLookaheadPoint(const std::vector<waypoint> &local_waypoints, const int &nearest_waypoint_index, const float &v_expect); // 计算预瞄点
	//waypoint calculateLookaheadPoint(const std::vector<waypoint> &local_waypoints, const int &nearest_waypoint_index, const float &v_expect, int &lookahead_index); // 计算预瞄点（MPC 用，输出预瞄点索引）
	//float pointToPathDistance(const waypoint &p1, const waypoint &p2);  // 计算车辆到路径段的有符号横向距离（MPC 用）
	Twist calculate_PurePursuit(const float &v_expect, const waypoint &lookahead_point);  // 纯跟踪计算和速度
	//Twist calculate_PurePursuit(const float &v_expect, const waypoint &lookahead_point, const waypoint &prev_point, const float &dist_to_turn);  // 纯跟踪计算（MPC 用，带转弯减速）

	float calculate_rotate_vel(const float &yaw);
	void publishCommand(const Twist &cmd);
	void heightFbCallback(const std_msgs::UInt16ConstPtr &msg);
	void waitDeckAtTop(ros::Rate &loop_rate); // 脱困前置：等刀盘升到最高（带超时兜底）

	void state_machine_run();
};