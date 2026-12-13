//
//  AnimationPresets.swift
//  PCL.Mac XE
//
//  与 PCL CE 一致的非线性动画曲线，参考其 PCL.Core.UI/Animation/Easings 实现。
//

import SwiftUI

enum PCLAnimation {
    /// 对应 PCL CE 的 `FluentEaseOut(Weak)`：起步快、末端缓慢收束。
    static func fluentEaseOut(_ duration: Double) -> Animation {
        .timingCurve(0.1, 0.9, 0.2, 1.0, duration: duration)
    }
    
    /// 对应 PCL CE 的 `BackEaseWithPowerOut(Weak)`：线性推进，末端轻微回弹。
    static func backEaseOut(_ response: Double) -> Animation {
        .spring(response: response, dampingFraction: 0.74)
    }
}
