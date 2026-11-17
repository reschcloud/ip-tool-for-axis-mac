// SPDX-License-Identifier: GPL-3.0-or-later

import AxisCore
import Foundation

let usage = tr("""
    axisctl – find and set up Axis devices

    Commands:
      list      search for devices
      info      show device information
      init      create the first administrator
      net       configure the network
      time      set time zone, clock, NTP
      restart   restart a device
      reset     factory defaults
      batch     configure several devices
      version   show the version

    Password from $AXIS_PASSWORD or prompted. Global option: --https-only
    """)

var args = Array(CommandLine.arguments.dropFirst())
let httpsOnly = args.contains("--https-only")
args.removeAll { $0 == "--https-only" }

switch args.first ?? "" {
case "version", "--version":
    print("axisctl \(AxisIPToolVersion.string)")
case "", "-h", "--help", "help":
    print(usage)
case let cmd:
    FileHandle.standardError.write(Data((tr(format: "axisctl: “%@” is not implemented yet", cmd) + "\n").utf8))
    exit(2)
}
_ = httpsOnly
