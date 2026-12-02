# Mac App Store submission

Marika’s Store edition is a sandboxed developer workspace for macOS 15 or later. The primary bundle identifier is `app.marika.desktop`. The local Store prototype uses `app.marika.testing.store` and a separate data container. The website edition has a different release process. [Distribution instructions](development.md#distribution)

## App Store Connect listing draft

| Field | Suggested entry |
| --- | --- |
| Name | Marika |
| Subtitle | Code, design and test on Mac |
| Primary category | Developer Tools |
| Keywords | developer,editor,design,testing,workspace,projects,tickets,API |
| Support URL | https://github.com/junkd0g/marika/issues |
| Marketing URL | https://marika.app |
| Privacy policy URL | https://marika.app/privacy.html once the release owner has published and checked the page |

**Description**

Open a project folder and keep its code, conversations, designs, tickets and test evidence in one Mac workspace. Edit files, draw an interface from reusable components, organize work by space and test an API request. These local tools work without an AI account.

For AI-assisted work, sign in with OpenAI and choose what to share. The included Codex agent can explain code, draft a ticket or help implement a change. Review its requests and follow its progress in the project conversation.

Use screenshots from the Store edition with sample project data. Mac screenshots must use an accepted 16:10 size, such as 2880 × 1800. [Apple’s screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/)

## Suggested notes for App Review

Marika works locally without a Marika account. To test the editor, choose **Open Project** and select a folder containing a text file. Select **Explore in Editor**, open the file, edit it and save. Quit and reopen the app to return to the project.

Open **Design** in the sidebar. Add a rectangle, double-click its label, then change its fill in the inspector. Under **Tickets**, create a ticket manually and attach an image. Both features work with AI sharing off.

To test AI, sign in with the supplied review account through **Settings → Agents**, enable **Allow sharing with OpenAI**, open **Chat** and ask “Summarize the text file in this project.” The agent ships inside the app. Sharing can be withdrawn in the same settings. Browser access for agents has its own project-level control and starts off.

Marika requests access to the project folders the user selects. It retains security-scoped bookmarks to reopen them. Its network client supports the AI provider, project websites and user-configured APIs. Incoming connections support local development servers and sign-in callbacks. The WebKit exception permits user-entered HTTP pages and development previews. Users choose whether to launch project commands. The App Store handles app updates.

## Release owner handoff

1. Register the production bundle ID and create or select its macOS record in App Store Connect. Set the marketing version and the next unused build number. Use the app and installer distribution certificates for the same team, with their private keys, and a matching provisioning profile when applicable. The packaging script verifies the embedded signatures, sandbox entitlements, helper architectures and installer signature. [Packaging instructions](development.md#distribution)
2. Publish the bundled policy at the listing URL. Open it without signing in and check the page actually displays the policy. Confirm the support URL and provide the private App Review contact and functional OpenAI test credentials in App Store Connect. Test the browser login and callback with that account on a clean Mac. [Apple’s review guidance](https://developer.apple.com/app-store/review/guidelines/)
3. Confirm App Privacy answers against the shipping provider’s actual retention and uses. The Store manifest records prompts and project content, shared images, shared page information, account ID and email as linked data for app functionality. Browser history and ticket media that stay on the Mac are local data. Verify any additional provider diagnostics, purposes or identifiers before submitting. [Apple’s App Privacy definitions](https://developer.apple.com/app-store/app-privacy-details/)
4. Answer the age rating questions for the general-purpose browser and AI features, confirm export-compliance answers for the shipping binaries and configure territories and pricing. Describe any provider subscription needed to exercise AI in review notes. [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/)
5. Validate the distribution-signed installer in Transporter or App Store Connect. On a clean Mac, use the real folder picker to open a project outside the sandbox, edit a file, relaunch and verify access. Exercise each integration advertised on the listing with its actual prerequisites. Select the processed build and screenshots when ready to submit. [Apple’s upload instructions](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)
