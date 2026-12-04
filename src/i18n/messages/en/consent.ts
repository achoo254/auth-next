/** Consent, scope descriptions, the device (Tunelo CLI) pages. */
export const enConsent = {
	"consent.pageTitle": "Allow access",
	"consent.titleForApp": "Allow {app} to use your {brand} account",
	"consent.titleExternal": "Allow an external app to use your {brand} account",
	"consent.redirect":
		"After you allow it, you go back to {host} with a code the app exchanges for tokens.",
	"consent.willBeAbleTo": "The app will be able to:",
	"consent.allow": "Allow",
	"consent.deny": "Deny",
	"consent.revokeHint":
		"You can remove this access any time on your account page.",
	"consent.externalNotice":
		"External app, not published by {brandDomain}. The app chose its own name and {brand} doesn't check who is behind it. Only allow it if you just connected it yourself (for example a coding agent using MCP).",
	"consent.lookalikeWarning":
		"This app's name looks like a {brandDomain} product, but it isn't one, and it sends you back to a website rather than to your own machine. Only allow it if you recognize the address above as the app you just connected yourself; otherwise, deny.",
	"consent.credentialsWarning":
		"Lets the app create new access keys and secrets for you. Only allow apps you trust.",
	"consent.botsAdminWarning":
		"Lets the app send every message addressed to your bots to another address (webhook), issue new bot tokens and delete bots. Only allow apps you trust.",
	"scope.openid": "Know who you are (your {brand} account ID)",
	"scope.profile": "See your name, username and profile picture",
	"scope.email": "See your email address",
	"scope.offlineAccess":
		"Stay signed in while you're not using the app (up to 30 days)",
	"scope.telegram": "Send notices to the Telegram chat you linked",
	"scope.mockRead":
		"See the Localman mock projects you can access, with their resources, schemas and data",
	"scope.mockWrite":
		"Create, edit and delete mock projects and resources on Localman, generate or reset data",
	"scope.clientRead":
		"See workspaces and their members, collections, requests and environments in the Localman API client you can access, and how they are shared (secret variables stay masked)",
	"scope.clientWrite":
		"Create, edit, delete and import collections and requests, set environment variables and manage workspaces in the Localman API client",
	"scope.clientSend":
		"Send requests for you through the Localman proxy, including to localhost through Tunelo (counts toward your proxy quota)",
	"scope.credentialsWrite":
		"Create personal access tokens, service account secrets and access keys on Localman",
	"scope.tunnelsOpen": "Open new tunnels with your account",
	"scope.tunnelsRead": "See your list of tunnels",
	"scope.chatRead":
		"See your conversations on Chat, read and search their messages, and see users and members",
	"scope.chatWrite":
		"Act on Chat as you: send, edit and delete messages, react and mark as read; create groups and channels, manage their members, invite links, topics and admins; mute and pin chats; manage contacts and blocked users; and manage incoming webhooks",
	"scope.botsRead":
		"See your bots on Chat, their webhook settings and delivery status (including failed deliveries)",
	"scope.botsWrite":
		"Create bots, edit their details and commands, retry or discard failed deliveries on Chat",
	"scope.botsAdmin":
		"Set or remove webhooks, issue new tokens and delete your bots on Chat",
	"scope.scribeRead":
		"Read your Scribe recordings and files: their transcripts, summaries, translations, speakers and bookmarks, search them and ask questions about them (read only)",
	"scope.kbRead":
		"Read and search the Knowledge Base documents you can read, your private ones included",
	"scope.kbWrite": "Save private notes to Knowledge Base as you",
	"scope.htRead":
		"Read your career journey on Hành Trình: your work history, income and salary, skills, certifications, plans and journal",
	"scope.htWrite":
		"Update your career journey on Hành Trình: your work history, income and salary, skills, certifications, plans and journal",
	"scope.htMoney":
		"See and change the amounts on Hành Trình: your income per year, salary and income goals",
	"scope.htIntel":
		"Hand over the security news your machine read to the Intelligence section on Hành Trình (it can read nothing else)",
	"scope.machinesWrite":
		"Add this machine to your machines in Chat and Localman",
	"scope.unknown": "Permission “{scope}”",
	"device.input.title": "Device sign-in",
	"device.input.subtitle":
		"Enter the code shown on your machine (for example in the tunelo terminal window).",
	"device.input.label": "Device code",
	"device.input.agentHint":
		"The code is shown in the terminal of the machine you want to connect.",
	"device.agent.purpose":
		"Allow Tunelo on this machine to use your account to control the machine remotely.",
	"device.error.noCode": "Enter the code shown on your machine.",
	"device.error.notFound":
		"That code isn't right. Check the code on your machine.",
	"device.error.expired":
		"The code has expired. Run the sign-in command on your machine again for a new code.",
	"device.error.used":
		"This code was already used. Run the sign-in command on your machine again.",
	"device.error.aborted": "Denied. The other machine won't get access.",
	"device.error.other":
		"The request couldn't be processed. Try again in a few minutes.",
	"device.confirm.title": "Check the device code",
	"device.confirm.subtitle": "Request from {device}.",
	"device.confirm.help":
		"Only continue if this code matches the one shown on your machine.",
	"device.confirm.match": "Code matches, continue",
	"device.onMachine": "{app} on {machine}",
	"device.unknownName": "unknown machine",
	"device.genericLabel": "device",
	"device.success.pageTitle": "Device allowed",
	"device.success.title": "Allowed",
	"device.success.subtitle": "{device} is now signed in to your account.",
	"device.success.alert":
		"Go back to the terminal; the machine continues by itself. You can close this page.",
	"device.success.manage": "Manage devices on your account page",
	"device.approve.title": "Approve device",
	"device.approve.question": "Allow {device}?",
	"device.approve.code": "Code: {code}",
	"device.approve.ip": "requested from IP {ip}",
	"device.approve.origin": "Request sent from {machine}, IP {ip}.",
	"device.approve.ipMismatch":
		"This request came from IP {ip}, not from the network of the browser you are using now ({here}). If you did not start it yourself on that machine, deny it.",
	"device.approve.onAccount": "With your account, it will be able to:",
	"device.approve.inApp": "In {app}, it will be able to:",
	"device.approve.agentWarning":
		"Only approve if you just ran the command on your own machine. Once approved, this machine can open tunnels and act as you in Chat and Localman until you sign it out on your account page.",
};
