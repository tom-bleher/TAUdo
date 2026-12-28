<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.png">
    <img src="assets/logo.png" width="280" alt="TAUdo logo">
  </picture>
</p>

# TAUdo

A macOS menu bar companion for Tel Aviv University students. It shows your Moodle deadlines and your progress in each course, and reminds you before things are due. Hebrew by default, with an English option.

**Lives in the menu bar:** the next deadline at a glance, everything that's due one click away. Open TAUdo from Spotlight or Launchpad for the same tabs in a regular window.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/menubar-he-dark.png">
    <img src="assets/screenshots/menubar-he.png" width="520" alt="TAUdo's menu bar item with its panel open">
  </picture>
</p>

**Tracks each course:** lectures, recitations and homework, and how far ahead or behind the class you are.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/panel-courses-he-dark.png">
    <img src="assets/screenshots/panel-courses-he.png" width="420" alt="The Progress tab">
  </picture>
</p>

**Syncs to your calendar:** each deadline as an all-day event with its due time and a done mark, in Apple Calendar or Google Calendar.

<p align="center">
  <img src="assets/screenshots/calendar-he.png" width="720" alt="TAUdo deadlines in Apple Calendar">
</p>

## Privacy

- TAUdo runs on your Mac. There is no TAUdo server and no account. It connects to:
  - Moodle, for your calendar export link.
  - [arazim-project.com](https://arazim-project.com), to download the semester's public course list for exam dates. Nothing about you is sent.
  - GitHub, to check for updates.
- With calendar sync on, your deadlines go into the calendar you pick, and so to iCloud or Google if that calendar lives there.
- It never sees your TAU password or your browser session.
  - Deadlines come from Moodle's calendar export link.
  - Submission status and course downloads come from the Firefox extension or the bookmark, which run in your own logged-in browser tab.
- Your data stays in `~/Library/Application Support/TAUdo/state.json`, readable only by you, since the calendar link is a key to your Moodle calendar.
- The bookmark carries a secret tied to your copy of TAUdo, so other web pages can't send it data. The extension talks to TAUdo directly (Firefox's native messaging) and sends nothing anywhere else.

## How the Moodle parts work

| What | How | Needs |
|---|---|---|
| Deadlines | Moodle's iCal export (`calendar/export_execute.php`), fetched hourly, on wake, and when you open the panel | Only the link |
| Submitted assignments | Assignments no longer on Moodle's to-do list (`core_calendar_get_action_events_by_timesort`) are checked on their own page: only `Submitted for grading` counts, or, in a group assignment every member must submit, a group draft that no longer lists you. It looks back two weeks before the browser's last complete check (three months on the first click, four at most). It looks ahead two months, plus any later month the calendar export has events in. Quizzes aren't marked: a quiz page lists abandoned and never-submitted attempts like finished ones, and the attempts API isn't open to the browser | The Firefox extension, or a click on the bookmark after you hand something in, while logged in |
| Lecture recordings | Each enrolled course's Panopto block (`block_panopto_get_content`), asked for its recordings. Panopto gives only names and links, newest first. Cubes open them by session number (`הרצאה 5`, `תרגול 07`, `תרגול שביעי`, `07 - …`); in a course whose lecture recordings have no numbers (named after the course or by weekday), they're numbered in date order. The course's menu lists them all, lectures and recitations by number | The extension or the bookmark |
| Course files | Moodle's *Download course content* zip if the course allows it. Otherwise `core_courseformat_get_state`, which gives files as `mod/resource/view.php?redirect=1` and folders as `download_folder.php` zips, plus files linked in section text | A click on the extension's button or the bookmark on the course page |

Some details:
- The Firefox extension checks everything when you open Moodle, at most once an hour, and only while TAUdo is open. A page that shows an assignment as submitted is reported at once, without asking Moodle for anything. It shares its code with the bookmark ([`extension/`](extension)).
- To keep checks quick, the browser remembers (in Moodle's site storage) which assignments it confirmed as submitted, and for a week which courses have no recordings block.
- If Moodle's calendar arrives without any of your upcoming deadlines, TAUdo keeps the ones it had and says so.
- *New semester…* in Settings › General sets the dates and moves finished courses to Past Courses. The old semester's exams stay until they're over (מועד ב can fall after spring starts), and you're told when an exam's date changes.
- Google Calendar can't alert you on the day of an all-day event, so with a calendar outside iCloud those reminders come from TAUdo on your Mac.
- Homework deadlines are matched to cubes by course and number (`תרגיל בית 3`, `הגשת שיעורי בית 3`, `HW 3`, `Problem Set 3`, …). Handing in any deadline of a number (e.g. the regular box or a late one) fills its cube.
- The iCal export has no submission status, so the footer shows both when deadlines last synced and when submissions were last checked. Once a deadline passes after that check, or when you refresh over an hour after it, the panel asks you to open Moodle or click the bookmark. If a check fails, TAUdo says so and changes nothing.
- Moodle courses are linked to your courses by name, or by the TAU course code if it appears in the course's files.
- Moodle's export only looks back a few days, so TAUdo keeps this semester's past events. A past event that's missing from the part of the past the export still covers was deleted or replaced (e.g. by an extension), so TAUdo drops it.
- Moodle's export has no links. The bookmark also sends each event's activity page from Moodle's calendar (`core_calendar_get_calendar_monthly_view`), so *Open in Moodle* on a deadline or homework cube, a reminder and a calendar event go there; before that, it opens Moodle's calendar on the due date.
- Cubes open on Moodle, never from disk. The bookmark reads each course page (`core_courseformat_get_state`) and a cube offers the items that belong to it: by the number next to a homework, recitation or lecture word ("הגשת שיעורי בית 7", "פתרון תרגיל בית 7", "תרגול 3"); by week, on that week's cubes ("רשימות שבוע 3" on lectures 5–6 at two a week, "שבוע 3 - תרגול 1" on recitation 3); dated recordings in date order ("הקלטת שיעור 20.10.26" is the first lecture); and course-wide notes ("רשימות", "סיכומי הרצאות") on every lecture. Only pages of courses with events in Moodle's calendar are read, so archive and training courses don't slow the click. Its assignment opens as *Submit in Moodle*. A cube with none opens its deadline's page, else the course. A deadline the calendar gave no link opens its assignment by name.
- An assignment also leaves the to-do list when its completion condition (e.g. viewing it) is met, hence the check on its page. Untick a deadline to override; TAUdo never re-applies the same report.
- TAU Moodle opens in guest mode, and guests get a session too. The bookmark only runs on pages with a logout link, and TAUdo ignores guest export links (`userid=1`).

## License

The code is under the [MIT License](LICENSE). The ring shapes in the logo come from Tel Aviv University's logo and are not covered by it.

TAUdo is not affiliated with or endorsed by Tel Aviv University. The TAU logo and name are the university's trademarks.
