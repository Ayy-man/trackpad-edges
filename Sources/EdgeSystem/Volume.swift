// The default output device's volume and mute, through CoreAudio.

import Foundation
import CoreAudio
import AudioToolbox

/// Reads and writes on one named audio device. `LiveVolume` uses these with whatever the default output
/// is at the moment of the call; the diagnostics use them to put a value back on the device they changed.
enum AudioOutput {
    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioDevicePropertyScopeOutput) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static var volumeAddress: AudioObjectPropertyAddress {
        address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
    }

    private static var muteAddress: AudioObjectPropertyAddress {
        address(kAudioDevicePropertyMute)
    }

    private static func isSettable(_ device: AudioObjectID, _ address: inout AudioObjectPropertyAddress) -> Bool {
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    /// The device sound goes to right now. The user changes it, so nobody should keep this.
    static func defaultDevice() -> AudioObjectID? {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        guard status == noErr, device != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return device
    }

    static func name(of device: AudioObjectID) -> String? {
        var address = address(kAudioObjectPropertyName, scope: kAudioObjectPropertyScopeGlobal)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &name) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    /// The exact value the device reports, or nil if it has no volume the software can set.
    static func rawVolume(of device: AudioObjectID) -> Float32? {
        var address = volumeAddress
        guard isSettable(device, &address) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr, !value.isNaN else { return nil }
        return value
    }

    /// False if the device has no settable volume or refused the value.
    static func setRawVolume(_ value: Float32, on device: AudioObjectID) -> Bool {
        var address = volumeAddress
        guard isSettable(device, &address), !value.isNaN else { return false }
        var value = min(max(value, 0), 1)
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr
    }

    /// nil if the device has no mute control on its output.
    static func isMuted(_ device: AudioObjectID) -> Bool? {
        var address = muteAddress
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    static func setMuted(_ muted: Bool, on device: AudioObjectID) -> Bool {
        var address = muteAddress
        guard isSettable(device, &address) else { return false }
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }
}

/// `VolumeControlling` on the real default output device.
final class LiveVolume: VolumeControlling {
    var volume: Double? {
        guard let device = AudioOutput.defaultDevice(), let value = AudioOutput.rawVolume(of: device) else { return nil }
        return Double(min(max(value, 0), 1))
    }

    /// Changes the level only. A muted device stays muted; unmuting is the caller's decision.
    @discardableResult func setVolume(_ value: Double) -> Double? {
        guard let target = unitClamped(value), let device = AudioOutput.defaultDevice() else { return nil }
        guard AudioOutput.setRawVolume(Float32(target), on: device) else { return nil }
        guard let now = AudioOutput.rawVolume(of: device) else { return target }
        return Double(min(max(now, 0), 1))
    }

    var isMuted: Bool? {
        guard let device = AudioOutput.defaultDevice() else { return nil }
        return AudioOutput.isMuted(device)
    }

    @discardableResult func setMuted(_ muted: Bool) -> Bool? {
        guard let device = AudioOutput.defaultDevice(), AudioOutput.setMuted(muted, on: device) else { return nil }
        return AudioOutput.isMuted(device) ?? muted
    }
}
