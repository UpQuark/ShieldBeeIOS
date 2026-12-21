# BEE-100: Keep blocking on across device restarts

Blocking runs through a local VPN. iOS only brings a VPN back by itself when its saved
configuration has "Connect On Demand" enabled, and ShieldBee never enabled it.

- [x] Enable Connect On Demand when blocking starts; disable it before a deliberate stop
- [x] Enable it once, on launch, for people whose VPN is already running when they update
- [x] Queue VPN requests so one made during launch waits for the configuration to load
- [x] Save whether a schedule started the VPN, so it can still end it after a relaunch
- [x] Base the Setup switch on whether blocking is wanted, so it can always be turned off
- [x] Unit tests pass (except the schedule label test, which already failed before this work)
- [ ] On a phone: restart with blocking on, VPN returns without opening the app
- [ ] On a phone: switch blocking off, VPN stays off
