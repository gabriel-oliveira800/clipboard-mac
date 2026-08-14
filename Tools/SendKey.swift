#!/usr/bin/env swift
import Cocoa

// Ferramenta de teste: envia um atalho real via CGEvent (mais fiel que o
// `keystroke` do AppleScript, que às vezes perde os modificadores).
// Uso: swift Tools/SendKey.swift <keyCode> [cmd] [shift] [option] [control]

guard CommandLine.arguments.count >= 2, let keyCode = UInt16(CommandLine.arguments[1]) else {
    FileHandle.standardError.write(Data("uso: SendKey.swift <keyCode> [cmd|shift|option|control]\n".utf8))
    exit(2)
}

var flags: CGEventFlags = []
for modifier in CommandLine.arguments.dropFirst(2) {
    switch modifier {
    case "cmd": flags.insert(.maskCommand)
    case "shift": flags.insert(.maskShift)
    case "option": flags.insert(.maskAlternate)
    case "control": flags.insert(.maskControl)
    default: break
    }
}

guard AXIsProcessTrusted() else {
    FileHandle.standardError.write(Data("sem permissão de Acessibilidade para enviar teclas\n".utf8))
    exit(1)
}

let source = CGEventSource(stateID: .combinedSessionState)
let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: true)
let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: false)
down?.flags = flags
up?.flags = flags
down?.post(tap: .cghidEventTap)
usleep(20_000)
up?.post(tap: .cghidEventTap)
