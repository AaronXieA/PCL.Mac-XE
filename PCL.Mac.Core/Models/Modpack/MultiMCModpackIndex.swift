//
//  MultiMCModpackIndex.swift
//  PCL.Mac XE
//

import Foundation

/// MultiMC / Prism Launcher 实例的 `mmc-pack.json`。
public struct MultiMCModpackIndex: Decodable {
    public struct Component: Decodable {
        public let uid: String
        public let version: String?
    }
    
    public let formatVersion: Int?
    public let components: [Component]
}
