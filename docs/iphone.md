# Plain on your iPhone

Read and edit your Mac's Markdown and YAML files on your iPhone. The app is not in the App Store: you build it in Xcode and put it on your own iPhone.

## What you need

- A Mac with Xcode 26 or 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen), which `brew install xcodegen` installs
- An iPhone with iOS 26 or newer, and its cable
- An Apple Account. A free one works for 7 days at a time: after that, run the app again from Xcode. Apple lists [the limits of a free account](https://developer.apple.com/help/account/basics/about-your-developer-account/)
- For your Mac's files: Plain 0.16 or newer on the Mac, and [Tailscale](https://tailscale.com) on both

## Put it on your iPhone

1. Get the source. Clone it rather than download the zip: the build reads the commit from git.

   ```sh
   git clone https://github.com/clementrog/plain.git
   cd plain/ios
   ```

2. Open `project.yml` in a text editor and find this line, under `PlainPhone`:

   ```yaml
   PRODUCT_BUNDLE_IDENTIFIER: com.clementrog.plain.ios
   ```

   Change `com.clementrog.plain.ios` to a name of your own, such as `com.yourname.plain`. The first one belongs to another team, so Apple refuses it for yours. Change it in this file, not in Xcode: the next step makes the Xcode project from it, each time.

3. Make the project and open it:

   ```sh
   xcodegen generate
   open Plain.xcodeproj
   ```

4. In Xcode, choose Xcode > Settings > Apple Accounts and sign in. Then click Plain at the top of the sidebar, the target PlainPhone, and Signing & Capabilities. Choose your team. A free account is a Personal Team.

5. Connect the iPhone with its cable, unlock it and tap Trust. At the top of Xcode's window, choose the scheme Plain, then your iPhone. If a Get button shows there, click it first: Xcode then downloads what it needs for iOS. If you see two schemes named Plain, one is the Mac app, and its build stops at `Unable to resolve module dependency: 'AppKit'`. Choose the other.

6. On the iPhone, turn on Settings > Privacy & Security > [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device). It is there once the iPhone has been connected to Xcode. The iPhone restarts: unlock it, tap Enable and type your passcode.

7. Back in Xcode, press <kbd>⌘R</kbd>. Plain opens on the iPhone.

If the iPhone says that the developer is not trusted, go to its Settings > General > VPN & Device Management, tap your account, then Trust. Open Plain again.

## Open your Mac's files

1. Turn on Tailscale on the Mac and on the iPhone, signed in to the same account.
2. On the Mac, open Plain's Settings (<kbd>⌘,</kbd>) > iPhone and turn on "Open this Mac's files on your iPhone". If Tailscale asks for your yes first, click Open Tailscale's Page…, say yes there, and turn it on again.
3. Click Add Folder… and choose at least one folder. Your iPhone can open the Markdown and YAML files in it.
4. On the iPhone, tap the gear, then Add a Mac, and scan the code in that window.

The files changed in the last 14 days are now under Recents on the iPhone. [The manual](manual.md#your-files-on-your-iphone) says what the iPhone can reach, and how to turn it off.

Without a Mac, the folder button opens a file from the iPhone's Files app.

## Update it

```sh
cd plain/ios
git pull --autostash
xcodegen generate
open Plain.xcodeproj
```

`--autostash` keeps your line in `project.yml`. Choose your team again, since the project is new, then press <kbd>⌘R</kbd>.

To have your team there each time, add it to `project.yml`, under `SWIFT_VERSION: "6.0"` and as far from the left:

```yaml
DEVELOPMENT_TEAM: YOURTEAMID
```

Once you have chosen your team in Xcode, `grep -m1 DEVELOPMENT_TEAM Plain.xcodeproj/project.pbxproj` shows its ID.
