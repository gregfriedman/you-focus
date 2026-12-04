go to apple.developer.com
login with g******@****ing.com
App Store Connect -> Add New App

YouFocus Safari Web Extension
org.youfocus.YouFocus


Tried to run safari-web-extension-packager
got error: `unable to find utility "safari-web-extension-packager", not a developer tool or in PATH`

sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer


xcrun safari-web-extension-packager /path/to/your/extension

### Testing on real iOS
In XCode, at top middle, select YouFocus (iOS) > ****'s iPhone


## Deploying
XCode
Product -> Archive
Window -> Organizer
Distribute ...
App Store Connect
Create Internal Testing Group
Add myself
on phone...
Get email invite
Install TestFlight from App Store
Click link in email
Click Install
Click Open
YouFocus app displayed


