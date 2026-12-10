# RediNotes web app

The same RediNotes (shelves, folders, free-form pages, PDF thumbnails, search) as a web app
you can add to the Home Screen. Hosted free on GitHub Pages from this `docs` folder.
No build step: plain HTML, CSS and JavaScript. PDF.js is in `vendor/`.

## Where your notes live

Your notes never go to GitHub. They stay in `~/Documents/RediNotes` in the same layout as the
Mac app (shelf folders, folder subfolders, `.page.json` for each page).

- **Mac (Chrome or Edge):** choose the RediNotes folder once. Every change is written straight
  into it. The app also keeps `RediNotes/_sync/RediNotes.rnsync` up to date and picks up
  changes the iPad or iPhone saved there.
- **iPad / iPhone (Safari, added to Home Screen):** notes are kept in the app on the device and
  work offline. Tap **Sync**, open `RediNotes/_sync/RediNotes.rnsync` from Files, then save the
  new sync file back over it.

When the same page is changed on two devices between syncs, the newer change wins.
Deleted things on the Mac go to `RediNotes/_Deleted`.
