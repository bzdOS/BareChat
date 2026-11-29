// GENERATED from requirements/features.xml
// GENERATED CODE — DO NOT EDIT BY HAND.
// Source: requirements/features.xml
// Regenerate with: dart run tool/gen.dart
// ignore_for_file: type=lint,public_member_api_docs

/// One shipped feature (generated from features.xml).
class BcFeature {
  final String version;
  final String issue;
  final String icon;
  final String title;
  final String description;
  const BcFeature({
    required this.version,
    required this.issue,
    required this.icon,
    required this.title,
    required this.description,
  });
}

/// All shipped features, newest first (generated).
const List<BcFeature> kFeatures = [
  BcFeature(
    version: '1.0.1',
    issue: 'FC #300',
    icon: 'login',
    title: 'Account Creation',
    description:
        'Create a new account directly in the app and land straight in your chats, no extra steps.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #211',
    icon: 'lock',
    title: 'Account Registration',
    description:
        'Sign up for a new account right inside the app and start chatting immediately with password login.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #663',
    icon: 'lock',
    title: 'Change Account Password',
    description:
        'Change your account password right from the app, and it takes effect immediately — even on homeservers that don\'t advertise support for it.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #42',
    icon: 'login',
    title: 'Configure Homeserver',
    description:
        'Point the app at your own homeserver and stay connected there even after you restart.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1712',
    icon: 'login',
    title: 'Direct Login Token Uri',
    description:
        'Open a Matrix link or paste an access token and get logged in without retyping your server or password.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1473',
    icon: 'autorenew',
    title: 'Handle Auth Token Generation',
    description:
        'Stay logged in with a secure token that refreshes itself — no need to sign in again after a short timeout.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #92',
    icon: 'devices',
    title: 'Handle Login Challenges',
    description:
        'Complete any CAPTCHA or single-sign-on challenge your server asks for and arrive straight in your chats.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #88',
    icon: 'login',
    title: 'Handle Ssl Tls Certificates',
    description:
        'Get a clear warning for self-signed or expired certificates and choose to proceed or see exactly why it failed, instead of a silent block.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2815',
    icon: 'login',
    title: 'Homeserver Configuration',
    description:
        'Use your organization\'s custom homeserver list and have it appear automatically during login.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1579',
    icon: 'login',
    title: 'Homeserver Discovery Connection',
    description:
        'Enter any homeserver address and let the app discover its setup automatically, or tell you plainly why it couldn\'t connect.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #236',
    icon: 'login',
    title: 'Identify Accounts In Menu',
    description:
        'Tell your accounts apart at a glance by homeserver address or custom names in the account menu.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1554',
    icon: 'login',
    title: 'Login Input Parsing',
    description:
        'Type any username or Matrix ID with dots, colons or underscores and sign in cleanly, including with the iPhone keyboard.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #239',
    icon: 'login',
    title: 'Login Network Resilience',
    description:
        'Log in even on a slow or spotty connection, or get a clear message instead of a frozen screen.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #238',
    icon: 'login',
    title: 'Login Session Lifecycle',
    description:
        'Stay logged in after you update or restart the app — no need to sign in again.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #114',
    icon: 'login',
    title: 'Login Ui Flow',
    description:
        'A clearer login screen, with labels that make sense and a sign-in button that won\'t submit your credentials twice if you tap it again.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #529',
    icon: 'lock',
    title: 'Login With Credentials',
    description:
        'Sign in with your username and password and go straight to your chats.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #134',
    icon: 'login',
    title: 'Login With Sso Oidc',
    description:
        'Sign in with your organization\'s single sign-on and return to the app already logged in.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #159',
    icon: 'delete_outline',
    title: 'Logout And Delete Account',
    description:
        'Remove any account from the app in one tap, even SSO accounts without retyping a password.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #165',
    icon: 'login',
    title: 'Multi Account Management',
    description:
        'Add several accounts and switch between them instantly, without signing out — they all keep receiving messages, even if you close the app completely.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #569',
    icon: 'lock',
    title: 'Password Login',
    description:
        'Sign in with just your password when that\'s how your account is set up.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #237',
    icon: 'cloud',
    title: 'Password Recovery',
    description:
        'Recover a forgotten password by email and get back into your account.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #170',
    icon: 'login',
    title: 'Phone Number Signup',
    description:
        'Register and log in using phone number-based authentication instead of username.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #128',
    icon: 'lock',
    title: 'Platform Specific Login Ux',
    description:
        'Complete login on iPhone without the keyboard covering the Next button, with password autofill ready when you need it.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'login',
    title: 'Registration Reliably Reaches Main Interface',
    description:
        'Finish registering and land on your chat list the first time, without needing to force-close and reopen the app.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2863',
    icon: 'login',
    title: 'Registration Tokens',
    description:
        'Sign up on servers that require an invite token by entering it during registration.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3276',
    icon: 'verified',
    title: 'Resend Registration Code',
    description:
        'Resend a verification code if it didn\'t arrive and finish signing up.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #173',
    icon: 'verified',
    title: 'Server Verification During Login',
    description:
        'See your homeserver\'s identity checked during login — quick enough that it never holds you up, but visible enough that you know it happened.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #72',
    icon: 'lock',
    title: 'Sso Saml Login',
    description:
        'Sign in through your company\'s SSO or SAML provider without needing a separate password.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #179',
    icon: 'cloud',
    title: 'Uia Password Input',
    description:
        'Confirm your password reliably when setting up key backup, with a working password field on both desktop and mobile.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'cloud',
    title: 'Release Bundle Is Self Contained',
    description:
        'Install the app on a fresh system and have it launch straight away with nothing extra to fetch.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'cloud',
    title: 'Version Number Coherent Across Release Channels',
    description:
        'See the same correct version number everywhere you installed the app, from the app info to the store listing.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1580',
    icon: 'call',
    title: 'Answer Incoming Calls',
    description: 'Answer incoming voice or video calls and connect right away.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #232',
    icon: 'videocam',
    title: 'Configure Calling Servers',
    description:
        'Make group video calls work even behind strict firewalls by configuring your calling servers.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #653',
    icon: 'call',
    title: 'Place Voice Video Calls',
    description:
        'Start a voice or video call with a contact right from the chat, and have it connect reliably.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #517',
    icon: 'chat',
    title: 'Adjust Message Display Size',
    description:
        'Adjust message text size to what suits you without breaking the layout.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1590',
    icon: 'chat',
    title: 'Always Display Message Timestamps',
    description:
        'Always see when each message was sent, no matter how you scroll or how messages are grouped.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'chat',
    title: 'Back Gesture Keyboard Precedence',
    description:
        'Use the back gesture while typing and see the keyboard dismiss first; a second back takes you back to the chat list.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #111',
    icon: 'devices',
    title: 'Clear Message Input On Rotation',
    description:
        'Keep what you\'re typing when you rotate the screen — nothing gets lost.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #632',
    icon: 'delete_outline',
    title: 'Compose Message And Send',
    description:
        'Type and send messages reliably with a working Send button and Enter key, even on iOS, and clear drafts when you don\'t need them.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2505',
    icon: 'language',
    title: 'Compose Rtl Text',
    description:
        'Write and read messages in Arabic or Hebrew with correct right-to-left layout, punctuation and mixed English words included.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2542',
    icon: 'chat',
    title: 'Custom State Event Support',
    description:
        'Send custom state updates to a room when your workflow or integration needs them.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #27',
    icon: 'chat',
    title: 'Delete Messages',
    description:
        'Delete a message and it is erased on your side right away; other participants keep their copy, marked with a red cross, unless they chose to erase.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #644',
    icon: 'add_reaction',
    title: 'Display And Close Message Sheets',
    description:
        'Open message details or reaction sheets over the timeline and return to exactly where you were when you close them.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #929',
    icon: 'call',
    title: 'Display And Play Video Messages',
    description:
        'Tap any video message and watch it play with synced sound, even large files that used to run out of memory.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1645',
    icon: 'chat',
    title: 'Display First Message In New Chat',
    description:
        'See your first message appear in a brand-new chat the moment you send it.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #630',
    icon: 'copy',
    title: 'Display Sent Messages When Offline',
    description:
        'See messages you sent while offline appear in the chat and get delivered automatically when you\'re back online.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3',
    icon: 'chat',
    title: 'Display Text Messages',
    description:
        'See every text message stay in the conversation in the right order without vanishing.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2850',
    icon: 'chat',
    title: 'Display Typing Indicators',
    description:
        'See who is typing right now with a smooth animated indicator.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1774',
    icon: 'devices',
    title: 'Display User Names Avatars And Unread Counts',
    description:
        'Read full long or Unicode names without cut-off, see unread counts clearly on narrow screens, and get timestamps that match your current time zone.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3213',
    icon: 'chat',
    title: 'Display User Presence In Messages',
    description:
        'See at a glance whether someone is online, away or offline right in the timeline.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'copy',
    title: 'Edit History Kept At Receiver',
    description:
        'Edited messages keep their earlier versions on your device unless you chose to erase.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #723',
    icon: 'chat',
    title: 'Edit Last Message On Key Up',
    description:
        'Press Up to instantly edit your last message without hunting for it.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #227',
    icon: 'chat',
    title: 'Edit Reply And Forward Messages',
    description:
        'Edit sent messages, reply with quoted context, and forward messages with all formatting, media and spoilers intact.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #765',
    icon: 'chat',
    title: 'Filter System Events In Timeline',
    description:
        'Hide system join/leave noise and keep your timeline focused on real messages.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #968',
    icon: 'dark_mode',
    title: 'Fix Reply Preview Color In Timeline',
    description:
        'Read reply previews in the right colours for light or dark mode.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #583',
    icon: 'camera_alt',
    title: 'Handle Link Previews In Messages',
    description:
        'See links unfurl into neat preview cards with title, description and image.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1762',
    icon: 'copy',
    title: 'Handle Links And Uris In Message Text',
    description:
        'Tap links to open them in the browser, maps for geo links, and copy any link with a right-click — with emails and URLs kept intact.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'delete_outline',
    title: 'Hide Message On This Device',
    description:
        'Delete for me hides a message on this device only; everyone else still sees it.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #505',
    icon: 'chat',
    title: 'Interact Messages Via Swipe',
    description:
        'Swipe left on any message to reply, with clear feedback and no accidental triggers while scrolling.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #665',
    icon: 'camera_alt',
    title: 'Interact With Images In Timeline',
    description:
        'Double-tap any image to zoom in and see WebP thumbnails at the correct shape.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #685',
    icon: 'devices',
    title: 'Load And Display Messages In Timeline',
    description:
        'Scroll through every message in order without missing messages or flicker.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #143',
    icon: 'chat',
    title: 'Load Message History',
    description:
        'Scroll up to load older messages and see the full history in order without gaps.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #20',
    icon: 'chat',
    title: 'Load Timeline From Server',
    description:
        'Open any chat and scroll through even large histories smoothly without blank screens or stutter.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #649',
    icon: 'delete_outline',
    title: 'Manage Pinned Messages In Chat',
    description:
        'Pin important messages to highlight them, unpin to clear them, and tap pinned links to jump straight to the message.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #5',
    icon: 'check_circle',
    title: 'Mark Messages Unread',
    description:
        'Mark chats as unread and see clearly which messages you haven\'t read yet.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2533',
    icon: 'chat',
    title: 'Media Upload And Format Support',
    description:
        'Upload several images at once without stalling, get clear errors for bad files, and use modern formats like AVIF.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #30',
    icon: 'notifications',
    title: 'Mention Users In Messages',
    description:
        'Mention someone by display name and make sure they get notified.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2630',
    icon: 'cloud',
    title: 'Message Persistence And Backup',
    description:
        'Back up your chat history and recover it on another device or account, without losing any messages.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'check_circle',
    title: 'Message Status Marks',
    description:
        'See at a glance whether your message was sent, delivered or read, and when the other side deleted theirs.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #101',
    icon: 'camera_alt',
    title: 'Navigate And Scroll Through Message History',
    description:
        'Follow links into history reliably, scroll without unexpected jumps, and read image captions clearly in dark mode.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #589',
    icon: 'camera_alt',
    title: 'Paste And Auto Download Images',
    description:
        'Paste an image from your clipboard and have it sent as an attachment or opened automatically.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #603',
    icon: 'call',
    title: 'Play Voice Messages From Timeline',
    description:
        'Play voice messages through your speaker or earbuds, even from bridged chats.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3048',
    icon: 'camera_alt',
    title: 'Pre Send Image Editing',
    description: 'Crop, rotate or draw on a photo before you hit send.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'devices',
    title: 'Preserve Message On Kill Mid Send',
    description:
        'Never lose a message you hit send on, even if the app is killed mid-send — it will still be there or delivered after restart.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1522',
    icon: 'chat',
    title: 'Prevent Auto Scroll On New Messages',
    description:
        'Stay where you\'re reading when new messages arrive — the timeline only jumps to the bottom if you were already there.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #15',
    icon: 'call',
    title: 'Record And Playback Voice Messages',
    description:
        'Record a voice message, send it, and play it back with clear audio and working controls.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #655',
    icon: 'chat',
    title: 'Render Forwarded Messages In Timeline',
    description:
        'See forwarded messages clearly marked without losing their content.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #562',
    icon: 'chat',
    title: 'Render Message Formatting',
    description:
        'See bold, italic, code, spoilers and bullet points rendered as intended, with special characters shown correctly.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #118',
    icon: 'chat',
    title: 'Render Special Message Event Types',
    description:
        'See special message types like notices and emotes styled appropriately for what they are.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #21',
    icon: 'chat',
    title: 'Reply To Messages',
    description:
        'Reply to any message and see the original context linked clearly with your reply.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'chat',
    title: 'Resend Queued Offline Messages On Reconnect',
    description:
        'Have every message you queued while offline delivered automatically once you\'re back online, in order and without duplicates.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #195',
    icon: 'cloud',
    title: 'Retry Failed Message Send',
    description:
        'See exactly which sends failed and retry them, without the timeline locking up.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2686',
    icon: 'chat',
    title: 'Schedule Message Sending',
    description:
        'Schedule a message to send later and have it delivered at the exact time you chose.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #53',
    icon: 'chat',
    title: 'Select And Copy Text In Messages',
    description:
        'Select any part of a message — or a whole code block — and copy it to keep formatting intact.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2462',
    icon: 'videocam',
    title: 'Send Files In Messages',
    description:
        'Send a file or video and have the recipient open or play it without errors.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #4',
    icon: 'chat',
    title: 'Send Multiple Files',
    description:
        'Select several files at once and send them together as one message.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2570',
    icon: 'topic',
    title: 'Share Location In Messages',
    description:
        'Share your current location or a live-updating location that recipients can follow without map errors.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #771',
    icon: 'chat',
    title: 'Show Selection Icons On Message Hover',
    description:
        'Hover or long-press a message to reveal selection controls for bulk actions.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #270',
    icon: 'add_reaction',
    title: 'Support Captions Emoji And Special Content',
    description:
        'See image captions, hidden spoilers and emoji shown at the right size.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2126',
    icon: 'chat',
    title: 'Support Message Threading',
    description:
        'Start a thread from any message and keep replies organised with scroll position preserved.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #292',
    icon: 'chat',
    title: 'Support Polls In Messages',
    description: 'Create polls and vote on them without errors.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1591',
    icon: 'chat',
    title: 'Timeline Layout And Navigation',
    description:
        'Move through the timeline with swipes and gestures that feel natural, with timestamps and names in place.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2680',
    icon: 'chat',
    title: 'Timestamp And Mention In Messages',
    description:
        'See timestamps in your preferred format and mentions that correctly notify the person.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2603',
    icon: 'language',
    title: 'Translate Messages',
    description:
        'Translate messages right inside the app in your chosen language.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #163',
    icon: 'chat',
    title: 'Use Slash Commands In Messages',
    description: 'Type slash commands like /shrug and see them run instantly.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2466',
    icon: 'verified',
    title: 'Verify Device In Messages',
    description:
        'If device verification fails or you cancel, see a clear human explanation instead of a blank error.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #531',
    icon: 'chat',
    title: 'View Message Timing Info',
    description:
        'Open message details to see when it was sent, delivered and read.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #71',
    icon: 'devices',
    title: 'View Read Status',
    description:
        'Know instantly who has read your message and when it was delivered, without needing to refresh.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #265',
    icon: 'chat',
    title: 'View Story And Media Messages',
    description:
        'Watch stories and media messages with their full context and metadata.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'lock',
    title: 'Chat List No Blanket Encryption Claim',
    description:
        'See honest encryption labels — no room is falsely marked encrypted or unencrypted in the list.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3185',
    icon: 'notifications',
    title: 'Configurable Security Notification Display',
    description:
        'Choose how prominently unverified-device warnings appear to keep chats tidy but secure.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1796',
    icon: 'lock',
    title: 'Configure Encryption',
    description:
        'Start new chats encrypted the way you and your server prefer.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #206',
    icon: 'lock',
    title: 'Display Encryption Status',
    description:
        'Tell at a glance in the room list and chat which conversations are encrypted.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'devices',
    title:
        'Distinguish Undecryptable From Unsupported And Block Unshareable Send',
    description:
        'See a real decrypt failure shown differently from an unsupported message type, and be warned before sending to someone you can\'t share keys with.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #145',
    icon: 'verified',
    title: 'Enable Cross Signing For Multi Account Verification',
    description:
        'Verify your devices across accounts with cross-signing to prevent impersonation.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'devices',
    title: 'Encrypt Local Message Store At Rest',
    description:
        'Those contents are encrypted in the store files, and the app still logs in, syncs, sends and receives normally against a real homeserver while they are.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'devices',
    title: 'Encrypt Session Tokens At Rest',
    description:
        'Keep your saved login tokens unreadable without the device\'s secure key, so copied files alone can\'t hijack your session.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2830',
    icon: 'call',
    title: 'Encrypted Voice Calls',
    description:
        'Make voice calls that are encrypted end-to-end so only you and the caller can hear.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #161',
    icon: 'devices',
    title: 'Manage Device Lifecycle And Security',
    description:
        'Manage your devices securely with correct persistence and password checks.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'devices',
    title: 'No Silent Send To Zero Recipients',
    description:
        'Get a clear notice instead of silent success if a message couldn\'t be shared with any of the recipient\'s devices.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'devices',
    title: 'Receive And Decrypt Message On Peer Device',
    description:
        'Receive messages from another person\'s device and see them decrypted correctly, not as an error placeholder.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'cloud',
    title: 'Receiver Decrypts Encrypted Call Signal',
    description:
        'Receive an encrypted call invite and have the app actually decrypt the offer to connect.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'devices',
    title: 'Recipient With Exhausted One Time Keys Still Reports Send Success',
    description:
        'Don\'t see a false success when the app couldn\'t actually share keys with a device that ran out of one-time keys.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1958',
    icon: 'cloud',
    title: 'Recover Encrypted Messages After Cache Clear',
    description:
        'Clear the app cache without losing the ability to read old encrypted messages.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'cloud',
    title: 'Restore Backup On Second Device',
    description:
        'Restore your encrypted backup on a new device and actually read the old messages.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #124',
    icon: 'cloud',
    title: 'Restore Encrypted Chat From Backup Or Recovery Key',
    description:
        'Recover all past encrypted chats from your backup or recovery key.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'lock',
    title: 'Second Recipient Sees Self Destruct Message',
    description:
        'Receive a disappearing message on another device, watch its countdown, and see it vanish on time.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2673',
    icon: 'cloud',
    title: 'Secure Recovery Key Handling',
    description:
        'Keep your recovery key hidden from casual view and not shown in plain text.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #100',
    icon: 'devices',
    title: 'Send Receive Encrypted Messages',
    description:
        'Exchange encrypted messages that only recipients can decrypt to the original text.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #126',
    icon: 'lock',
    title: 'Support Self Destruct Messages',
    description:
        'Send a self-destructing message that vanishes after its timer while staying encrypted.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'devices',
    title: 'Surface Crypto Diagnostics By Default',
    description:
        'Find crypto failures in the app\'s own logs without needing a hidden environment variable.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'lock',
    title: 'Undecryptable Event Says Waiting For Key Or Key Unavailable',
    description:
        'See whether a message that can\'t be read yet is still waiting for its key or will never be readable here.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #252',
    icon: 'add_reaction',
    title: 'Custom Emoji Display And Loading',
    description:
        'See custom emoji load quickly with correct colours and transparency.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #12',
    icon: 'add_reaction',
    title: 'Custom Emoji Input And Fonts',
    description:
        'Type emoji from your keyboard and see custom fonts render with smart suggestions.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2500',
    icon: 'add_reaction',
    title: 'Emoji Autocomplete Control',
    description:
        'Turn off emoji autocomplete so typing colons doesn\'t pop up suggestions.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1803',
    icon: 'add_reaction',
    title: 'Emoji Color Rendering',
    description: 'See emoji in full colour, not washed out or monochrome.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2484',
    icon: 'add_reaction',
    title: 'Emoji Deletion Accuracy',
    description:
        'Delete an emoji and have it stay deleted without reappearing.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #623',
    icon: 'camera_alt',
    title: 'Emoji In Message Content',
    description: 'Send emoji as text that renders, not as a static image.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #943',
    icon: 'add_reaction',
    title: 'Emoji Picker Keyboard Navigation',
    description:
        'Pick emoji with just the keyboard — arrows and Esc, no mouse needed.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1915',
    icon: 'add_reaction',
    title: 'Emoji Picker Send Behavior',
    description:
        'Have the emoji picker close itself automatically when you send.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #290',
    icon: 'search',
    title: 'Emoji Reaction Search Autocomplete',
    description:
        'Search for reactions by name instead of scrolling through every category.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #504',
    icon: 'add_reaction',
    title: 'Emoji Sticker Picker Theming',
    description:
        'See the emoji and sticker pickers match the app\'s current theme.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #22',
    icon: 'add_reaction',
    title: 'Gif Animation Performance',
    description: 'Watch GIFs play at their intended speed, not too fast.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #150',
    icon: 'add_reaction',
    title: 'Reaction Creation And Management',
    description:
        'React to messages cleanly without duplicates and see reactions in order per user.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2220',
    icon: 'notifications',
    title: 'Reaction Notification',
    description: 'Get notified when someone reacts to your message.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #97',
    icon: 'add_reaction',
    title: 'Render Emoji And Stickers Across Platforms',
    description:
        'See emoji and stickers at the right shape and size on any platform, with a picker that\'s easy to browse.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2658',
    icon: 'collections_bookmark',
    title: 'Save And Collection Stickers',
    description:
        'Save stickers from chats to your own collection for quick reuse.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1755',
    icon: 'collections_bookmark',
    title: 'Sticker Busy Background Removal Linux',
    description:
        'Upload a photo with a busy background on Linux and have the background removed automatically for a clean sticker.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1755',
    icon: 'collections_bookmark',
    title: 'Sticker Busy Background Removal',
    description:
        'Upload a photo with a busy background and get a clean sticker with the background removed.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1755',
    icon: 'collections_bookmark',
    title: 'Sticker Busy Background Removal Windows',
    description:
        'The app applies automatic subject-segmentation background removal before saving it to the pack, and the resulting sticker displays with a transparent background.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1749',
    icon: 'collections_bookmark',
    title: 'Sticker Image Expansion Display',
    description:
        'Tap a sticker to see the full image, not a placeholder or broken frame.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #509',
    icon: 'collections_bookmark',
    title: 'Sticker Pack Management',
    description:
        'Import and organise sticker packs, handle duplicates and non-Latin names, and have solid backgrounds made transparent.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #538',
    icon: 'collections_bookmark',
    title: 'Sticker Sizing And Layout',
    description:
        'Adjust sticker size in settings and see them render consistently, with the picker not covering your messages.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2543',
    icon: 'add_reaction',
    title: 'Text Reaction Input Handling',
    description:
        'Send multi-word text reactions that display in full without cutting off.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #94',
    icon: 'language',
    title: 'Format Dates Times Per Locale',
    description: 'See dates and times formatted for your locale and region.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'language',
    title: 'Locale Review Status Kept Honest',
    description:
        'Keep the review-status badges in the locale picker honest about what translations are actually shipped.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'language',
    title: 'Offered Locale Completeness Disclosed',
    description:
        'See clearly whether a language you pick is fully translated or only partial.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #253',
    icon: 'language',
    title: 'Provide Language Selection',
    description: 'Switch the whole app to your preferred language instantly.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #130',
    icon: 'language',
    title: 'Support Multiscript Input And Rendering',
    description:
        'Type in any script with your native keyboard and see it render correctly without corruption.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #63',
    icon: 'language',
    title: 'Support Rtl Text Rendering',
    description:
        'Use the app in Arabic or Hebrew and have layout and text direction adapt automatically.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2576',
    icon: 'collections',
    title: 'Access Internal Media Library',
    description:
        'Browse your in-app media library of all previously shared images and videos.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1660',
    icon: 'collections',
    title: 'Attach Files To Message Composition',
    description: 'Pick a file to attach and send it along with your message.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'collections',
    title: 'Auto Save Incoming Media',
    description:
        'Switch on Auto-save media in a chat and new photos and videos from others land in your gallery on their own.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2174',
    icon: 'camera_alt',
    title: 'Capture Photos With Device Camera',
    description:
        'Open the camera from the composer and capture a photo to attach instantly.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2592',
    icon: 'collections',
    title: 'Clean Up Temporary Downloaded Files',
    description:
        'Have temporary downloaded files cleaned up automatically so they don\'t fill your disk.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #79',
    icon: 'camera_alt',
    title: 'Close Image Viewer By Click',
    description: 'Click the background to close the image viewer instantly.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #25',
    icon: 'collections',
    title: 'Copy Paste Media Desktop',
    description:
        'Paste images or files from your desktop clipboard directly into the message box.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'delete_outline',
    title: 'Decrypted Media Not Plaintext At Rest',
    description:
        'Photos and videos from encrypted chats are not left readable on disk, and they are deleted when you erase the message or forget the room.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1747',
    icon: 'camera_alt',
    title: 'Disable Auto Image Display',
    description:
        'Turn off automatic image previews in chats when you want to save data.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3051',
    icon: 'camera_alt',
    title: 'Dismiss Fullscreen Image View On Back Gesture',
    description:
        'Close the fullscreen image with a back gesture and land back in the chat.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2392',
    icon: 'collections',
    title: 'Display Animated Gif Format',
    description:
        'See GIFs, including Tenor ones, actually animate instead of a frozen frame.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #200',
    icon: 'camera_alt',
    title: 'Display Images Without Flicker',
    description:
        'See each image appear once and stay put while you scroll, instead of blanking and redrawing.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1962',
    icon: 'videocam',
    title: 'Display Video Correct Aspect Ratio',
    description:
        'Watch a video at its true aspect ratio, never stretched or squeezed.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'collections',
    title: 'Distinguish File Picker Error From Cancel',
    description:
        'Know when opening the file picker actually failed, instead of it looking the same as cancelling.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1584',
    icon: 'camera_alt',
    title: 'Edit Image Captions',
    description: 'See and edit the caption that goes with an image.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2104',
    icon: 'camera_alt',
    title: 'Edit Images Before Sending',
    description: 'Crop, rotate, adjust or filter an image before you send it.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'delete_outline',
    title: 'Erase Cached Media For Unattributed Cases',
    description:
        'Erased or forgotten media is removed from your device in every case, not only when the chat was open.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'camera_alt',
    title: 'Exif Stripper Removes Real Gps Tags',
    description:
        'Trust that stripping location data really removes the GPS tags from a photo while leaving the image intact.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #667',
    icon: 'videocam',
    title: 'Fullscreen Video Viewing With Controls',
    description:
        'Watch videos full screen, change the speed, and go back without pop-ups getting in the way.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'camera_alt',
    title: 'Guard Unavailable Camera Capture',
    description:
        'Never see a camera option the app cannot deliver, and get a clear message instead of a crash.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1501',
    icon: 'camera_alt',
    title: 'Handle Image Orientation',
    description:
        'See photos the right way up, whether they were taken in portrait or landscape.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2001',
    icon: 'collections',
    title: 'Handle Special Chars In Filenames',
    description:
        'Send or save files with quotes and other special characters without errors.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1824',
    icon: 'videocam',
    title: 'Hide Video Playback Controls',
    description:
        'Watch video unobstructed, with playback controls appearing only when you tap.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1917',
    icon: 'collections',
    title: 'Load User Profile Images',
    description: 'See profile pictures and room avatars load and stay cached.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2495',
    icon: 'camera_alt',
    title: 'Navigate Image Viewer Without Closing Chat',
    description:
        'Exit the image viewer back to your chat without accidentally closing the conversation.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3214',
    icon: 'notifications',
    title: 'Open Downloaded Files From Download Manager',
    description:
        'Open a downloaded file from the download notification or history in the right app.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2009',
    icon: 'collections',
    title: 'Open Media Instead Of Saving',
    description:
        'Tap a received file to open it in your usual viewer instead of being asked to save it first.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #666',
    icon: 'collections',
    title: 'Open Pdf Documents On Tap',
    description:
        'Tap a PDF attachment to open and read it in a document viewer.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1564',
    icon: 'camera_alt',
    title: 'Paste Images From System Clipboard',
    description:
        'Copy an image anywhere and paste it straight into a message, with no saving first.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1573',
    icon: 'camera_alt',
    title: 'Paste Media On Mobile',
    description:
        'Paste a picture from your gallery straight into the message box as a draft attachment.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #110',
    icon: 'camera_alt',
    title: 'Paste Upload Images From Sources',
    description:
        'Share an image by pasting or picking it, with the same easy flow either way.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'delete_outline',
    title: 'Permanent Media Archive',
    description:
        'Photos and files you sent or received stay on your device when you clear the cache, and you can see their size and delete them yourself.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #941',
    icon: 'call',
    title: 'Play Video Files In Timeline',
    description:
        'Play a video right in the timeline, with sound in sync all the way through.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #610',
    icon: 'videocam',
    title: 'Playback Webm Video Format',
    description: 'Watch WebM videos play correctly with no rendering glitches.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2887',
    icon: 'videocam',
    title: 'Preview And Control Media Display In Timeline',
    description:
        'Choose whether images and videos show inline in the timeline or only as links.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #18',
    icon: 'collections',
    title: 'Preview And Render Media Urls',
    description:
        'See a thumbnail or player for shared media right in the chat, without opening another app.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1800',
    icon: 'call',
    title: 'Record Voice Messages With Proper Audio Levels',
    description: 'Record voice messages at a clear, consistent volume.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'videocam',
    title: 'Recover Media Pick Lost To Process Death',
    description:
        'Pick a photo and have it land in the composer even if Android restarts BareChat mid-pick.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'camera_alt',
    title: 'Remove Metadata Covers Png And Mp4',
    description:
        'PNG pictures and MP4 or MOV videos lose their metadata too when Remove metadata is on.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1717',
    icon: 'camera_alt',
    title: 'Rename Image Files Correctly',
    description:
        'Send several images with the same name and get clean, incremented filenames instead of broken ones.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #553',
    icon: 'camera_alt',
    title: 'Render Images Full Display Width',
    description:
        'See images scale to fill the chat width on large desktop screens.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #282',
    icon: 'camera_alt',
    title: 'Restore Wallpaper Customization',
    description:
        'Set an image as your chat background and have it stay that way.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #694',
    icon: 'videocam',
    title: 'Save Received Media',
    description:
        'Save a received photo or video to your device without errors.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #725',
    icon: 'collections',
    title: 'Select Multiple Attachments',
    description:
        'Attach several files at once without reopening the picker each time.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'collections',
    title: 'Send Original With Exif By Default',
    description:
        'Photos are sent exactly as they are, with their metadata, unless you switch on Remove metadata.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #708',
    icon: 'collections',
    title: 'Share And Forward Media And Messages',
    description:
        'Share or forward messages and media to other rooms and people.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #971',
    icon: 'camera_alt',
    title: 'Share Media To Correct Room',
    description:
        'The app opens with a room/chat selection dialog, not defaulting to an arbitrary previously-viewed room.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #559',
    icon: 'collections',
    title: 'Share Screenshots From System Apps',
    description:
        'Send a screenshot from your phone\'s share menu straight to BareChat.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #257',
    icon: 'camera_alt',
    title: 'Strip Exif And Metadata From Images',
    description:
        'Send photos with location and metadata stripped, protecting your privacy.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #46',
    icon: 'call',
    title: 'Support Audio Playback',
    description: 'Play voice messages and audio attachments right in the chat.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1842',
    icon: 'call',
    title: 'Support Media Sending On Web',
    description:
        'Attach and send files, images, video and audio on the web just like on mobile.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #70',
    icon: 'videocam',
    title: 'Upload Video Messages',
    description:
        'Send videos in full quality, including 4K and slow-motion clips from your phone.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #180',
    icon: 'dark_mode',
    title: 'Video Display With Theme Integration',
    description: 'See videos sized and styled to match the rest of the chat.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1632',
    icon: 'camera_alt',
    title: 'Zoom Images On Tap',
    description:
        'Pinch an image to zoom in and out, with the zoom following your fingers.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2510',
    icon: 'language',
    title: 'Date Locale Translation',
    description:
        'See timestamps and dates in your own language and locale format.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #198',
    icon: 'auto_awesome',
    title: 'Moderation Commands With Mentions',
    description:
        'Use slash commands with user mentions that parse correctly as mention pills.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #152',
    icon: 'auto_awesome',
    title: 'Room Knocking Request',
    description:
        'Ask to join a restricted room by sending a knock request for moderators to review.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #627',
    icon: 'auto_awesome',
    title: 'Store Version Metadata',
    description:
        'Build a release version where the version code and name match what app stores expect.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #182',
    icon: 'call',
    title: 'Voice Video Calling Webrtc',
    description:
        'Start or receive a voice or video call that works end-to-end between real devices.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #688',
    icon: 'admin_panel_settings',
    title: 'Block And Ignore Users',
    description: 'Block, ignore, or ban users to keep them out of your rooms.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #656',
    icon: 'admin_panel_settings',
    title: 'Manage Admin Permissions',
    description:
        'Give trusted members admin powers and control which servers can join a room.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #678',
    icon: 'delete_outline',
    title: 'Redact And Clean Room Messages',
    description:
        'Delete individual messages or clear a room\'s entire message history.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #37',
    icon: 'settings',
    title: 'Account Display Correct Settings',
    description:
        'See your display name, avatar and account name shown correctly in settings, special characters included.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #912',
    icon: 'settings',
    title: 'Add App Version Identification',
    description:
        'Have the app identify its version to servers, making logs and debugging easier.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #622',
    icon: 'devices',
    title: 'Biometric App Unlock',
    description:
        'Unlock the app with your fingerprint or face instead of typing a passphrase.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #272',
    icon: 'settings',
    title: 'Configure Story Visibility',
    description:
        'Choose who is allowed to see your story, leaving out bots and bridged users.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2817',
    icon: 'copy',
    title: 'Copy Access Token From Session',
    description:
        'Copy your access token in a form you can share with a developer or another client.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2626',
    icon: 'settings',
    title: 'Customize Profile Fields',
    description:
        'Add custom fields to your profile to show more about yourself.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #607',
    icon: 'settings',
    title: 'Customize Ui Layout Sidebar And Gestures',
    description:
        'Arrange the chat list and navigation to suit the way you work.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'delete_outline',
    title: 'Delete Own Story End To End On Real Homeserver',
    description:
        'Delete a story and trust it is really gone from the server, not just hidden on your device.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'settings',
    title: 'Delete Own Story',
    description:
        'Delete your own story before it expires so it disappears for everyone right away.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #64',
    icon: 'settings',
    title: 'Location Sharing And Data Privacy Config',
    description:
        'Share your live location and understand exactly what data leaves the app.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1655',
    icon: 'devices',
    title: 'Manage Device Names',
    description:
        'Rename a device session without reusing a name you just removed.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #258',
    icon: 'settings',
    title: 'Message And Event Display Correct',
    description:
        'Read story text, clear away error events, and see long code blocks scroll instead of overflowing.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1867',
    icon: 'settings',
    title: 'Message Input Keyboard Handling',
    description:
        'Type comfortably with the keyboard open, with the message box never hidden behind it.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2467',
    icon: 'delete_outline',
    title: 'Preserve Chat History',
    description:
        'Keep your conversations safely, with no messages vanishing on their own.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2837',
    icon: 'settings',
    title: 'Prevent Chat Loss',
    description:
        'See your rooms stay in the chat list instead of disappearing unexpectedly.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'settings',
    title: 'Read Cached Room History Offline',
    description:
        'Read messages you have already received even when there is no connection.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #65',
    icon: 'cloud',
    title: 'Recover From App Error States',
    description:
        'See clear, readable error messages when something goes wrong and carry on without restarting.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1699',
    icon: 'cloud',
    title: 'Recover From Chat Backup',
    description:
        'Restore your messages, rooms and metadata from a backup exactly as they were.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'autorenew',
    title: 'Restore Room List After Process Death',
    description:
        'Reopen the app and find every joined room back in your list, even after the system closed it.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'settings',
    title: 'Settings Display Name Fetch Failure Visible To User',
    description:
        'Know when your display name could not be loaded, so you do not overwrite it with a blank one.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'notifications',
    title: 'Settings Screen Survives Optional Profile Endpoint Failure',
    description:
        'Open Settings even when one profile field fails to load, with the rest of the screen intact.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #772',
    icon: 'settings',
    title: 'Submit Bug Reports With Long Content',
    description:
        'Report a bug with long error messages and links and know nothing gets cut off.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #991',
    icon: 'settings',
    title: 'User Can Set Custom Nicknames',
    description:
        'Give yourself a nickname and rename rooms to names that mean something to you.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #154',
    icon: 'settings',
    title: 'Web Links And Matrix Url Handling',
    description:
        'Open web links and matrix.to links straight to the right page or message.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'language',
    title: 'Whats New Backfill User Facing Copy',
    description:
        'The description reads as a short, plain-language statement of what the feature lets the user do, not as an internal requirements-document acceptance/goal clause written for engineers and QA.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'settings',
    title: 'Whats New Feature Copy Is User Facing',
    description:
        'Read What\'s New entries written as features for people, not internal test notes.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'settings',
    title: 'Whats New Meaningful On First Launch',
    description:
        'Start fresh without the whole feature list treated as new, and see real upgrades described in plain language.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #515',
    icon: 'notifications',
    title: 'Android Bubbles Messaging',
    description:
        'Get accurate styled message notifications with a published conversation shortcut.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #563',
    icon: 'devices',
    title: 'Android Call System Integration',
    description:
        'Use the speakerphone button during calls and have the screen switch off at your ear.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'search',
    title: 'Android Control Names Reach The Platform Tree',
    description:
        'Move screen-reader focus to search and the composer buttons and hear each one\'s own name.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #963',
    icon: 'cloud',
    title: 'Android Data Backup',
    description: 'Back up and restore chat data on Android without errors.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #96',
    icon: 'devices',
    title: 'Android Display Layout',
    description:
        'Use the login screen on phones with notches, cutouts or on-screen navigation without content hiding under the bars.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1531',
    icon: 'devices',
    title: 'Android Image Permission',
    description:
        'Pick several images at once and be asked once before they are compressed and sent.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #565',
    icon: 'devices',
    title: 'Android Tablet Variants',
    description:
        'Use the chat list and chat on a large Android tablet without anything clipped or overlapping.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2493',
    icon: 'devices',
    title: 'App Version Accuracy',
    description:
        'See the exact app version you are running in settings and system app info.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #788',
    icon: 'devices',
    title: 'Bundles Required Native Libraries',
    description:
        'Install a native build that includes every library it needs, so it starts cleanly.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'devices',
    title: 'Claim Https Matrixto Scheme And Flatpak Confirm',
    description:
        'Open im.barechat: or matrix: links from a real installed Snap, whose desktop entry declares both schemes.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #565',
    icon: 'devices',
    title: 'Complete Tablet Listing And Coverage',
    description:
        'Open devices, the room directory and the space browser on a tablet with the layout intact.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'add_reaction',
    title: 'Composer Controls Meet Minimum Touch Target',
    description:
        'Tap the quick-reaction buttons and every composer control with a full-size touch target.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'lock',
    title: 'Composer Text Field Has Own Semantics Node',
    description:
        'Have the message composer read as its own text field to a screen reader, separate from the banners around it.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #597',
    icon: 'devices',
    title: 'Desktop App Contact Management',
    description:
        'Add contacts on desktop and save a Matrix contact to your system address book.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #81',
    icon: 'search',
    title: 'Desktop Keyboard Shortcuts',
    description: 'Use familiar desktop shortcuts for search and quitting.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'verified',
    title: 'Flatpak Build Step Is Network Free',
    description:
        'Know the Flatpak build resolves every Dart and Rust dependency from vendored sources, with no network.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #594',
    icon: 'devices',
    title: 'Handles Back Navigation Gesture',
    description:
        'Have back always do what the screen implies — close a dialog, leave a room, go back — never log you out.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #974',
    icon: 'devices',
    title: 'Handles Device Rotation And Redraws Layout',
    description:
        'Rotate your device and see the layout redraw correctly and stay usable.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #177',
    icon: 'devices',
    title: 'Integrates With Desktop Shell',
    description:
        'See the app\'s own icon and name in the taskbar and tray, with window controls that behave.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2499',
    icon: 'devices',
    title: 'Ios Testflight Distribution',
    description:
        'Install beta versions early through TestFlight before public release.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #530',
    icon: 'devices',
    title: 'Ipad Macos Ui Sizing',
    description:
        'Read and adjust the contact list text size on iPad and macOS.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #89',
    icon: 'devices',
    title: 'Launches Reliably Across Locale Configurations',
    description:
        'Launch the app whatever mix of languages your device is set to, without crashes.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #506',
    icon: 'devices',
    title: 'Launches Reliably On Native Linux Builds',
    description:
        'Install and launch the native Linux build and keep text fields responsive.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #959',
    icon: 'videocam',
    title: 'Limits Battery Drain During Media Playback',
    description:
        'Play media for a long time without the app draining battery after it stops.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1781',
    icon: 'devices',
    title: 'Maintains Single App Session Across Desktop',
    description:
        'Keep one running session on desktop that survives a desktop-environment switch and never duplicates.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #138',
    icon: 'devices',
    title: 'Manage Local Storage Growth',
    description:
        'See the app\'s storage use in system settings and have old cached media pruned over time.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2388',
    icon: 'topic',
    title: 'Manages Password And Pin Credentials',
    description:
        'Change your password and enter your PIN reliably, including edge cases like leading zeros.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #40',
    icon: 'topic',
    title: 'Mobile Biometric App Lock',
    description:
        'Unlock with biometrics, and recover access if you forget your PIN.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #84',
    icon: 'videocam',
    title: 'Mobile Camera Access',
    description:
        'Take photos and videos with the camera and send them from the app.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'devices',
    title: 'No Layout Overflow At Narrow Screen Width',
    description:
        'Open a chat at a narrow width without the header or composer icons overflowing or being clipped.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1679',
    icon: 'devices',
    title: 'Opens Deep Links To Target Room',
    description:
        'Open a Matrix deep link straight to the right room, with no share dialog in between.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #19',
    icon: 'camera_alt',
    title: 'Preserves In Progress Input Across Rotation',
    description:
        'Rotate mid-message and keep what you were typing or capturing.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #62',
    icon: 'verified',
    title: 'Publishes Platform Specific Installers',
    description:
        'Get a complete, correctly built package from the Debian, Linux archive or Play Store channel.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #565',
    icon: 'devices',
    title: 'Remaining Tablet Screens And Listing',
    description:
        'Use the remaining screens on a tablet without clipping, and find the app listed as tablet-available.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #160',
    icon: 'videocam',
    title: 'Renders Media Reliably On Ios',
    description:
        'Open chats with images or video on iOS, even on an older device, without blank screens or crashes.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #785',
    icon: 'devices',
    title: 'Respects Long Press Interaction Preferences',
    description:
        'Have long-press follow your system delay and vibration settings.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #148',
    icon: 'devices',
    title: 'Respects System Accessibility Preferences',
    description:
        'Turn on your system\'s "reduce motion" setting and have the app honour it.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #937',
    icon: 'devices',
    title: 'Scrolls Content Across Input Devices',
    description: 'Scroll smoothly with a mouse wheel, stylus or trackpad.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #105',
    icon: 'devices',
    title: 'Supports Command Line Arguments',
    description:
        'Launch the desktop build with arguments like --version and get an answer without the GUI.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #572',
    icon: 'devices',
    title: 'Supports Non Standard Linux System Services',
    description:
        'Run the app on Linux setups away from stock GNOME, systemd or NetworkManager and still reach login and sync.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2590',
    icon: 'notifications',
    title: 'Add Macos Desktop Notification Support',
    description:
        'Get a native macOS desktop notification with the message content.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #196',
    icon: 'notifications',
    title: 'Avoid Spurious System Notifications',
    description:
        'Use the app without unexpected system notifications like \'pasted from keyboard\' on Android 12.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3167',
    icon: 'notifications',
    title: 'Clear Notifications On Message Read',
    description:
        'See notifications dismiss automatically when you read the message in the app.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #533',
    icon: 'notifications',
    title: 'Configure Notification Delivery And Timing',
    description:
        'Choose delivery options like \'only first unread\' or separate personal and room controls.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2250',
    icon: 'notifications',
    title: 'Configure Unified Push Provider',
    description:
        'Pick which UnifiedPush provider (ntfy, Gotify, etc.) carries your notifications.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1930',
    icon: 'notifications',
    title: 'Customize Notification Sounds By Room',
    description:
        'Set different notification sounds for specific rooms and a default for the whole app.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2320',
    icon: 'notifications',
    title: 'Dismiss Push Unavailable Dialog Permanently',
    description:
        'Dismiss the \'push not available\' dialog with \'do not show again\' and never see it again.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2123',
    icon: 'notifications',
    title: 'Display Notification Badge On App Icon',
    description:
        'See an accurate unread badge on the app icon, which clears once all messages are read.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'notifications',
    title: 'Graceful Cold Launch Detection On Unsupported Platforms',
    description:
        'Start the app without a repeated unhandled-platform-call error on every launch.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #913',
    icon: 'notifications',
    title: 'Honor Notification Settings Across Installs',
    description:
        'Notification mute and hide-content settings persist across all install methods.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2615',
    icon: 'notifications',
    title: 'Maintain Session When Opening From Notification',
    description:
        'Tap a notification and stay logged in without the session dropping.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #169',
    icon: 'notifications',
    title: 'Multi Account Notifications',
    description:
        'Get notifications for messages across all accounts signed into the same app.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #109',
    icon: 'notifications',
    title: 'Mute And Silence Notifications',
    description:
        'Mute notifications or hide their content without breaking other toggles.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #737',
    icon: 'notifications',
    title: 'No Auto Open On Notification',
    description:
        'Receive a notification without the app switching rooms; tap it to open when you\'re ready.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1556',
    icon: 'notifications',
    title: 'Notification Audio Alerts',
    description:
        'Choose a notification sound and hear audio alerts when messages arrive.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #664',
    icon: 'notifications',
    title: 'Notification Display Room Avatar',
    description: 'See the correct room or sender avatar in each notification.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #61',
    icon: 'notifications',
    title: 'Notification Expansion Grouping',
    description:
        'Group or expand multiple notifications from the same room so you can scan them.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #228',
    icon: 'notifications',
    title: 'Perform Quick Actions From Notification',
    description:
        'Reply or mark as read directly from the notification without opening the app.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1920',
    icon: 'notifications',
    title: 'Prevent Duplicate Push Notifications',
    description:
        'Get exactly one notification per new message, never zero and never duplicates.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #566',
    icon: 'notifications',
    title: 'Prevent Noisy System Notifications',
    description:
        'Turn off notifications for edits, avatar changes, or redactions independently of new-message alerts.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2735',
    icon: 'notifications',
    title: 'Reduce Unified Push Notification Delay',
    description:
        'Receive notifications within seconds of a message arriving on the server.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #544',
    icon: 'notifications',
    title: 'Register For Push Notifications',
    description:
        'Register with the native push service so notifications reach your device.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #49',
    icon: 'notifications',
    title: 'Show Message Preview In Notification',
    description:
        'See the sender\'s name and actual message text in every notification, never blank or placeholder.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #201',
    icon: 'notifications',
    title: 'Suppress Notifications When Active',
    description:
        'Stay in a room without getting notified of new messages in it, while other rooms still notify.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #41',
    icon: 'notifications',
    title: 'Tap Notification To Open Room',
    description:
        'Tap a notification and land in the right room with the triggering message visible.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #187',
    icon: 'notifications',
    title: 'Unifiedpush Android Support',
    description:
        'Receive notifications through UnifiedPush when your app distributor supports it.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1690',
    icon: 'search',
    title: 'Accurate Relevant Search Results',
    description:
        'See clean search results limited to real messages, with full display names that don\'t overflow.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #576',
    icon: 'search',
    title: 'Filter Chat List Archived Unread',
    description:
        'Filter the chat list to show only archived, unarchived, unread, or read chats.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #247',
    icon: 'add_reaction',
    title: 'Filter Emoji Pack Selection',
    description:
        'See only relevant emoji and sticker packs without clutter from empty ones.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1667',
    icon: 'camera_alt',
    title: 'Filter File Types Media Picker',
    description:
        'Filter the file picker to show only the file types you\'re looking for.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #193',
    icon: 'verified',
    title: 'Find Contacts Users By Display Name',
    description:
        'Search for users or contacts by their display name to start a chat.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #31',
    icon: 'search',
    title: 'Find Rooms To Join',
    description: 'Search or filter rooms by name to find and join one quickly.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #50',
    icon: 'search',
    title: 'Safe Room Selection When Forwarding',
    description:
        'See clearly which room is the forward destination before you confirm.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #248',
    icon: 'search',
    title: 'Search Chats By Name Keywords',
    description:
        'Search for chats by name or keywords to find a conversation fast.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #17',
    icon: 'search',
    title: 'Search Destination When Forwarding',
    description:
        'Use search inside the forward dialog to quickly find the target room.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'search',
    title: 'Search Full Room History On Server',
    description:
        'Find old messages by search without having to scroll the room\'s history back first.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #700',
    icon: 'search',
    title: 'Search Gif Content',
    description:
        'Search for animated GIFs and insert the right one into your chat.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #11',
    icon: 'search',
    title: 'Search In File Picker Dialogs',
    description:
        'Search for files or shared content to find what you need without scrolling.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #57',
    icon: 'search',
    title: 'Search Keyboard Navigation',
    description: 'Navigate and dismiss search results using only the keyboard.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #9',
    icon: 'search',
    title: 'Search Messages In Room',
    description: 'Search for specific messages in a room by typing a query.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #259',
    icon: 'camera_alt',
    title: 'Select Filter Images In Gallery',
    description:
        'Select and filter multiple images in the gallery picker with a persistent selection.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3320',
    icon: 'videocam',
    title: 'Unified Media Picker',
    description:
        'Pick both images and videos from a single unified media picker.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #226',
    icon: 'search',
    title: 'Add Remove Rooms From Spaces',
    description:
        'Add rooms to a space from search and remove them when they no longer belong.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #229',
    icon: 'topic',
    title: 'Chat Sizing Switching Apps',
    description:
        'Return to a correctly sized chat after switching apps, in any orientation.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #287',
    icon: 'topic',
    title: 'Collapse Expand Spaces Sidebar',
    description:
        'Collapse or expand the spaces sidebar to free up screen space.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1986',
    icon: 'topic',
    title: 'Complete Spaces Sidebar Feature',
    description:
        'Use the spaces sidebar at any depth, with the order you set and a sidebar you can resize or collapse.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #662',
    icon: 'topic',
    title: 'Create Name Validate Spaces',
    description:
        'Create a named space and be stopped from nesting a space inside itself.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #222',
    icon: 'topic',
    title: 'Distinguish Rooms Spaces Ui',
    description:
        'Tell rooms and spaces apart in search and across the app at a glance.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1844',
    icon: 'topic',
    title: 'Dm Auto Selection On Open',
    description: 'Open a direct message and land straight in its conversation.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #220',
    icon: 'topic',
    title: 'Empty State Messaging',
    description:
        'Get clear guidance when a list is empty instead of a blank screen.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #692',
    icon: 'topic',
    title: 'Hide Low Priority Rooms',
    description: 'Hide low-priority rooms to keep the main list uncluttered.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2172',
    icon: 'topic',
    title: 'Join Accept Space Invitations',
    description:
        'Accept an invitation to a space and get access to all of its rooms.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #10',
    icon: 'topic',
    title: 'Join Public Rooms',
    description:
        'Find and join public rooms from the directory, a web link or another homeserver.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #267',
    icon: 'topic',
    title: 'Merge Story Rooms Across Admins',
    description:
        'See a story room several admins share as one correctly attributed entry.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1959',
    icon: 'topic',
    title: 'Multi Account Room Context Switching',
    description:
        'Switch between accounts and open each account\'s rooms in the right context.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #271',
    icon: 'topic',
    title: 'Organize Spaces Hierarchy Add Spaces',
    description:
        'Nest spaces inside spaces to build a hierarchy that matches your projects.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #133',
    icon: 'topic',
    title: 'Reject Leave Room Invitations',
    description:
        'Reject invitations and leave rooms without being auto-joined.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #144',
    icon: 'topic',
    title: 'Reorder Spaces Rooms In List',
    description:
        'Reorder spaces and rooms in the sidebar to match your own workflow.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1986',
    icon: 'topic',
    title: 'Room Avatar Name Layout',
    description:
        'See a room\'s full name beside its avatar without it being cut off.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #243',
    icon: 'checklist',
    title: 'Room List Filtering And Organization',
    description:
        'Filter the room list by direct chats or groups and organise rooms into folders.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #36',
    icon: 'topic',
    title: 'Room Metadata Display',
    description:
        'Open room details and member lists that load reliably and sort members correctly.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #167',
    icon: 'devices',
    title: 'Room Name Sync And Defaults',
    description:
        'Keep room names across restarts and devices, and see a useful name for rooms that have none.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #907',
    icon: 'devices',
    title: 'Room Read Status Sync',
    description: 'Keep your read markers in sync across all of your devices.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #728',
    icon: 'topic',
    title: 'Room State Persistence',
    description:
        'Reopen a room and find your place kept, still joined and without a join prompt.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #38',
    icon: 'notifications',
    title: 'Room Upgrade Tombstone Handling',
    description:
        'Follow a room upgrade to its new version automatically, with old versions explained instead of broken.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1826',
    icon: 'topic',
    title: 'Sort Rooms By Activity',
    description: 'Sort rooms by their latest message to see what is active.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #93',
    icon: 'topic',
    title: 'Space Chat And Navigation',
    description:
        'Move between a space, its rooms and its own chat without losing your place or hitting a blank screen.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #142',
    icon: 'topic',
    title: 'Space List Discovery Display Refresh',
    description:
        'See all your joined spaces and watch them update as rooms and spaces change.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #940',
    icon: 'topic',
    title: 'Space Permissions Moderation',
    description:
        'Keep control over who is allowed to create new rooms and spaces.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2378',
    icon: 'topic',
    title: 'Space Preview Room Updates',
    description:
        'Preview a space with its name and member-room icons kept up to date.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #153',
    icon: 'topic',
    title: 'Space Restricted Rooms',
    description:
        'Open and take part in rooms that belong to a space you are in.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1955',
    icon: 'topic',
    title: 'Space Scroll Tooltip Interaction',
    description:
        'Scroll and pick items in the spaces list without tooltips getting in the way.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #6',
    icon: 'topic',
    title: 'Space Unread Indicators',
    description: 'Spot which spaces have unread messages at a glance.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1986',
    icon: 'topic',
    title: 'Spaces Sidebar Route Coverage',
    description:
        'Keep the spaces sidebar visible throughout the app, not just on a few screens.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'topic',
    title: 'Story Room Type Detection',
    description:
        'Have a room created with a custom type still recognised as that type by every member.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1775',
    icon: 'topic',
    title: 'Suggest Rooms In Spaces',
    description:
        'Mark important rooms as suggested so space members can find them.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #26',
    icon: 'delete_outline',
    title: 'Text Input Accessibility',
    description:
        'Edit text quickly with standard keyboard shortcuts for deleting words and moving the cursor.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'topic',
    title: 'Unnamed Room Fallback Reflects Real Membership',
    description:
        'See a room with no name labelled by its actual members, never as "Empty Room".',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #34',
    icon: 'topic',
    title: 'User Profile Display Names',
    description:
        'Keep multi-word display names intact for you and for everyone who sees you.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #291',
    icon: 'topic',
    title: 'Whitespace Trim Chat Overview',
    description: 'See a tidier, more compact chat list with no wasted space.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2785',
    icon: 'palette',
    title: 'Accessibility Max Font Input',
    description:
        'Text input field remains fully usable and not clipped or cut off.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2766',
    icon: 'dark_mode',
    title: 'Amoled Theme Variant',
    description:
        'Pick a true-black AMOLED theme that saves power on OLED screens.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #207',
    icon: 'topic',
    title: 'App Lock Theme Compliance',
    description:
        'Use app lock with PIN or biometrics and have it obey your theme.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2453',
    icon: 'devices',
    title: 'App Switcher Privacy Display',
    description:
        'Switch apps and see hidden content in the app switcher preview for privacy.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #618',
    icon: 'palette',
    title: 'Avatar Display Customization',
    description:
        'Hide your profile picture in chats or resize avatars on the chat screen.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'dark_mode',
    title: 'Bubble Color Theme Extension Has No Callers',
    description:
        'See message bubbles painted with one consistent color scheme that matches your chosen theme.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3120',
    icon: 'dark_mode',
    title: 'Complete Formal Wcag Audit',
    description:
        'Rely on the app meeting WCAG accessibility criteria for contrast, structure and announcements.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #7',
    icon: 'dark_mode',
    title: 'Custom Accent Color',
    description:
        'Pick a custom accent color that shows up in buttons and highlights across the app.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1572',
    icon: 'dark_mode',
    title: 'Custom Theme Configuration',
    description:
        'Choose sub-theme variants and theme-file settings to tune how the app looks.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #80',
    icon: 'dark_mode',
    title: 'Dark Gray Theme Variant',
    description:
        'Choose from multiple dark theme variants, including dark gray alongside pure black.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #59',
    icon: 'dark_mode',
    title: 'Dark Theme Navigation Bar',
    description:
        'Use dark theme on EMUI with the bottom navigation bar respecting the dark colors.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #32',
    icon: 'dark_mode',
    title: 'Dark Theme Rendering',
    description:
        'Switch between light and dark themes with correct colors and no errors on all platforms.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #615',
    icon: 'palette',
    title: 'Hide State Events Persistence',
    description:
        'Toggle \'hide unimportant state events\' and have the choice persist across restarts.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'BareChat',
    icon: 'palette',
    title: 'Interactive Control Addressable By Label',
    description:
        'Reach every button and control by its spoken name instead of guessing a position.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1569',
    icon: 'palette',
    title: 'Keyboard Ui Performance',
    description:
        'No lag or visual stuttering occurs when keyboard shows or hides.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #155',
    icon: 'dark_mode',
    title: 'Lock Screen Theme Adherence',
    description: 'See the lock screen styled with your chosen theme colors.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2254',
    icon: 'palette',
    title: 'Match Menu Icons To Actions',
    description:
        'Trust that every menu icon matches the action next to it, including leaving a room.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #107',
    icon: 'dark_mode',
    title: 'Material You Dynamic Theming',
    description:
        'Match the app\'s colors to your Android 12+ wallpaper with Material You dynamic theming.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #1968',
    icon: 'palette',
    title: 'Modal State After Room Kick',
    description:
        'Have an open room details page close itself automatically when you are removed from the room.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #511',
    icon: 'devices',
    title: 'Multi Account Orientation Reset',
    description:
        'Rotate the screen and keep your selected account and layout intact.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #136',
    icon: 'palette',
    title: 'Rendering Performance Optimization',
    description:
        'Launch the app fast with no long blocking delay before a usable screen.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #23',
    icon: 'palette',
    title: 'Room List Visual Improvements',
    description:
        'See a polished room list with collapsible favorites and sidebar resizing.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #274',
    icon: 'palette',
    title: 'Scroll Visualization',
    description:
        'Keep track of your position while scrolling through stories and carousels.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #58',
    icon: 'dark_mode',
    title: 'Scrollbar Styling',
    description: 'See scrollbars that match the current theme as you scroll.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #726',
    icon: 'dark_mode',
    title: 'System Buttons Status Bar Theming',
    description:
        'See correct dark theme colors in the Android system buttons and status bar.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #140',
    icon: 'dark_mode',
    title: 'System Theme Detection Windows',
    description:
        'Switch system theme to light or dark on Windows and have the app follow automatically.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3302',
    icon: 'language',
    title: 'Text Direction Rendering',
    description:
        'Read Arabic, Hebrew and Farsi right-to-left while Latin text stays left-to-right, even mixed in one message.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #503',
    icon: 'dark_mode',
    title: 'Theme Aware Ui Elements',
    description:
        'See menus, dialogs and every control follow the light or dark theme you pick.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #727',
    icon: 'palette',
    title: 'Transparent Avatar Background Rendering',
    description:
        'View transparent areas in avatars and channels without unwanted background colors.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #56',
    icon: 'palette',
    title: 'Transparent Navbar Variant',
    description:
        'See a transparent Android navigation bar that blends with the app\'s theme.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #188',
    icon: 'palette',
    title: 'Typography Consistency',
    description:
        'Read messages, code blocks, and UI text with consistent, readable typography.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #47',
    icon: 'palette',
    title: 'Ui Scaling And Sizing',
    description:
        'Use the app on high-DPI displays, large monitors, or tablets with responsive scaling.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3120',
    icon: 'dark_mode',
    title: 'Wcag Contrast Met',
    description:
        'Read message bubbles and muted captions clearly, with contrast that meets WCAG AA in every theme.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3120',
    icon: 'dark_mode',
    title: 'Wcag Headings And Live Regions Met',
    description:
        'Have screen titles announced as headings and changing status text read aloud automatically.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #3120',
    icon: 'palette',
    title: 'Web Accessibility Compliance',
    description:
        'Navigate the app with keyboard, screen reader, or focus with visible focus indicators.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #51',
    icon: 'dark_mode',
    title: 'White Flash Dark Theme',
    description:
        'Launch in dark mode without a white flash before the theme applies.',
  ),
  BcFeature(
    version: '1.0.1',
    issue: 'FC #2118',
    icon: 'palette',
    title: 'Window Default Aspect Ratio',
    description: 'Open the desktop app and get a 16:9 window by default.',
  ),
];
