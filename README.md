# Branchline

Branching history for SketchUp 2022 and newer. Every undoable action becomes a step on a visual map. Go back, try something else, and the old path stays as its own branch.

## Install

SketchUp > Extensions > Extension Manager > Install Extension > `branchline-1.1.2.rbz`. Restart SketchUp after an update. Then open Extensions > Branchline > Branchline History.

## Good to know

- Going to a recent step uses SketchUp's own undo, which brings everything back. For older steps and other branches a snapshot is loaded: geometry, components, materials and tag assignments come back; scenes, styles, shadows and tag visibility stay as they are now.
- Every restore is checked against what was recorded and rolled back if it doesn't match. A restore is itself one undoable action.
- SketchUp doesn't tell extensions what an action was called. Names come from the active tool and what changed, and you can rename any step.
- Camera moves and selections are not undoable actions, so they are not steps.
- Each step stores a copy of the model. Big models: pick a lighter preset in Settings > Presets (five, from Lightest to Heaviest; new installations use Detailed).
- English and Ukrainian. The language follows the system by default; change it in Settings > Appearance. Names you typed are never translated.
- Settings > Presets shows a Custom profile as soon as you change any setting, listing each change next to its default.
- Histories live next to the model: `house.skp` gets a folder `house.branchline` with its first change. Move or copy the two together and the history comes along, also to another computer. Models that are only opened get no folder.
- Until a model is saved for the first time, its history waits in `%LOCALAPPDATA%\Branchline\unsaved`. It also stays there, temporarily, when the folder next to the model can't be written to. The list of projects is in `%LOCALAPPDATA%\Branchline` too. Histories made with version 1.0.0 are not used any more.
- Settings > Projects shows every history with its size. Slim down old ones (keeps the map, drops most snapshots) or delete them. Model files are never touched.

## Map controls

Wheel zooms, drag pans, click opens the details drawer with a before/after slider, double-click goes there. Arrow keys move between steps, Enter goes, B branches, S stars, / searches, 0 fits.

## Development

- `src/` is the plugin. `node dev/serve.js` shows the panel at http://localhost:4173 with made-up data.
- `node test/run.js <folder>` runs the engine tests against a simulated SketchUp, in four parallel parts. The folder needs `npm i @ruby/3.2-wasm-wasi @ruby/wasm-wasi`.
- Languages: English text in the code is the key, translations are in `src/branchline/i18n/uk.json`. `node test/i18n_test.js` lists missing or unused ones. `http://localhost:4173/?lang=uk` shows the panel in Ukrainian.
- Package: from `src`, `tar -a -c -f ../branchline.zip branchline.rb branchline`, then rename to `.rbz`.
