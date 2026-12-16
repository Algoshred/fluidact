# Privacy

FluidAct runs on your Mac. Algoshred, which publishes it, runs no FluidAct servers and receives nothing from the app: no analytics, no crash reports, no usage data.

## What goes to the AI you choose

To carry out a request, FluidAct sends the following to the AI service you picked in **Settings > AI**:

- what you typed or said, after it has been turned into text on your Mac
- the conversation so far
- what FluidAct reads to do the job: the text of the front window, screenshots, and the output of commands it runs, which can include the contents of files

| You chose | It goes to | Their terms |
| --- | --- | --- |
| ChatGPT | OpenAI, under your ChatGPT account and plan. Requests are sent with storage turned off. | [OpenAI privacy policy](https://openai.com/policies/privacy-policy) |
| Claude API key | Anthropic, under your API account | [Anthropic privacy policy](https://www.anthropic.com/legal/privacy) |
| Gemini API key | Google, under your API key. On Google's free tier, Google may use what you send to improve its products. | [Gemini API terms](https://ai.google.dev/gemini-api/terms) |
| Claude Code | Anthropic, through the Claude Code installed on your Mac and its sign-in | [Anthropic privacy policy](https://www.anthropic.com/legal/privacy) |

When you ask about your calendar, reminders, contacts or notes, FluidAct reads them directly, with your permission, and what it finds goes to the AI in the same way. It reads only what the request needs: events in the asked-for dates, contacts matching a name, notes matching some words.

Coding tasks are handed to Claude Code or Codex, which send your project's code to Anthropic or OpenAI under their own sign-in.

FluidAct never reads or sends anything from password managers, System Settings, terminals or itself, and leaves them out of screenshots. You can block other apps in **Settings > Safety**.

## What stays on your Mac

- **Your voice.** Speech is recognised on your Mac, by Apple's on-device recogniser or by Whisper. Audio is never sent anywhere or saved. Replies are read aloud by macOS voices.
- **The wake phrase.** While "Hey …" is on, the microphone stays open and speech is recognised on your Mac. Nothing is sent or kept unless the phrase is heard.
- **Keys and sign-ins.** Your Claude and Gemini API keys and ChatGPT sign-in are kept in your login keychain. They are never written to files or logs, and never passed to commands or coding agents.
- **Settings** in `~/.fluidact/config.json`.
- **The assistant's notes** in `~/.fluidact/memory.md`, if memory is on (it is by default): short sentences about routes that worked and facts you told it. They go to the AI you choose with each request. View, edit, delete or turn them off in Settings > Memory.
- **A record of every action** in `~/.fluidact/audit.jsonl`: which tool ran, its details such as a command or web address, and whether you approved it. Text FluidAct typed is recorded only as a character count.
- **Output of commands and coding tasks** in `~/.fluidact/logs`.
- **Whisper models**, if you use Whisper, in `~/.fluidact/whisper`.

## Other connections

- `generativelanguage.googleapis.com`, to check a Gemini key and list the models it can use.
- `auth.openai.com`, when you sign in to ChatGPT or it renews your sign-in.
- `huggingface.co`, to download a Whisper model, only if you choose Whisper.
- Web pages FluidAct opens for you, in your browser.

## Removing your data

- In **Settings > AI**, choose **Sign out** for ChatGPT, which also tells OpenAI to end the sign-in, and **Remove saved key** for Claude or Gemini.
- Quit FluidAct and delete the `~/.fluidact` folder.
- What was sent to an AI service is governed by that service. See its privacy policy above.

## Questions

Open an issue on the project's GitHub page. For anything sensitive, see [SECURITY.md](SECURITY.md).
