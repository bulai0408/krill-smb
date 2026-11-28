# KrillSMB

KrillSMB.framework contains:

- **libsmb2** by Ronnie Sahlberg and contributors, <https://github.com/sahlberg/libsmb2>, under the
  GNU Lesser General Public License, version 2.1 or (at your option) any later version. The release
  and commit built into this framework are recorded in `libsmb2.lock` of the source repository.
  libsmb2 is unmodified.
- A Swift wrapper around it, under the same licence.

The complete source of the framework, with the scripts that build it, is at
<https://github.com/bulai0408/krillplayer-smb>, tagged with the version in the framework's
`Info.plist`. The framework is a dynamic library: to use a modified libsmb2, change the sources,
run `Scripts/build-xcframework.sh <version>` and replace `KrillSMB.framework` in the application
with your build.

The text of the licence is in `LICENCE-LGPL-2.1.txt` next to this file.
