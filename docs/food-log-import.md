# Food log import → Health Connect (food-log fork)

This fork of OpenNutriTracker adds two things on top of everything the app
already does:

1. **Import a food log from a JSON file** — whole days, grouped by meal,
   with amounts, macros and micronutrients. You see every entry before it is
   saved, and importing the same file twice skips what is already in the
   diary.
2. **Write the diary to Health Connect** — every entry becomes its own
   nutrition record named with the food and amount (for example
   `Chicken breast, grilled (150 g)`), with the right meal type and every
   nutrient the diary has for it. Google Health shows exactly what was
   eaten, never just "Lunch".

## Install

1. On your Android phone, open the fork's **Releases** page
   (`https://github.com/zycjam876/OpenNutriTracker/releases`).
2. Tap the newest `ont-food-log-….apk`. If Android asks, allow your browser
   to install apps.
3. Open **ONT Food Log**. It installs next to the Play Store app if you have
   that, rather than replacing it.

Updates: install the newer APK over the old one. Your data stays.

## Turn on Health Connect writing

Settings → Health Connect → **Write food diary to Health Connect**. Allow
"Nutrition" when Health Connect asks. The last 30 days are sent right away.

From then on every entry you add, edit or delete — by hand or by import — is
mirrored within a couple of seconds. **Send past days** re-sends the last 30
days at any time; records already sent are replaced, not duplicated.

Only the active profile's diary is written, and only when that profile has
the switch on.

## Import a file

Settings → Import custom food data → **JSON** → **Import meals (json)** →
pick the file → check the list → **Import**.

## File format

The most convenient shape is one object with a list of meals, each holding
its items:

```json
{
  "meals": [
    {
      "date": "2026-12-03",
      "mealType": "lunch",
      "time": "12:30",
      "items": [
        {
          "name": "Chicken breast, grilled",
          "amount": 150,
          "unit": "g",
          "kcal": 248,
          "protein": 46.5,
          "carbs": 0,
          "fat": 5.4,
          "sodium_mg": 111,
          "cholesterol_mg": 128
        },
        {
          "name": "Brown rice, cooked",
          "amount": 1,
          "unit": "cup",
          "kcal": 218,
          "protein": 4.5,
          "carbs": 45.8,
          "fat": 1.6,
          "fiber": 3.5,
          "magnesium_mg": 86
        }
      ]
    }
  ]
}
```

A plain array of items (each with its own `date` and `mealType`) works too,
as does the app's original single-object format.

### Fields

All nutrient values are **totals for the amount eaten**, not per 100 g.

| Field | Required | Meaning |
| --- | --- | --- |
| `name` | yes | Food name as it should appear in Google Health. |
| `kcal`, `protein`, `carbs`, `fat` | yes | Energy (kcal) and macros (g). |
| `amount`, `unit` | no | Amount eaten. Default `100` `g`. Any unit works (`g`, `ml`, `cup`, `slice`…); it is shown as written. |
| `mealType` | no | `breakfast`, `lunch`, `dinner` or `snack`. Default `snack`. |
| `date` | no | `YYYY-MM-DD`. Default today. May include a time: `2026-12-03T12:30`. |
| `time` | no | `HH:MM`, 24-hour. Without it, Health Connect gets 8:00 / 12:30 / 18:30 / 15:30 for breakfast / lunch / dinner / snack. |
| `brand` | no | Shown after the name: `Rolled oats · Quaker (40 g)`. |
| `id` | no | Your own stable id for the entry (for example a spreadsheet row id). |
| `serving_size` | no | Typical serving, used when the food is re-logged from saved meals. |

On a meal group, `date`, `mealType` and `time` apply to every item that does
not set its own.

Optional nutrients, flat on the item or inside a `"nutrients": {…}` object:

| Grams | Milligrams | Micrograms |
| --- | --- | --- |
| `sugar`, `fiber`, `saturated_fat`, `monounsaturated_fat`, `polyunsaturated_fat`, `trans_fat` | `cholesterol_mg`, `sodium_mg`, `potassium_mg`, `magnesium_mg`, `calcium_mg`, `iron_mg`, `zinc_mg`, `phosphorus_mg`, `vitamin_c_mg`, `vitamin_b6_mg`, `niacin_mg` | `vitamin_a_ug`, `vitamin_d_ug`, `vitamin_b12_ug` |

### Re-importing

Each imported entry gets a fixed id: your `id` if you gave one, otherwise a
fingerprint of its date, time, meal, name, amount and unit. Importing the
same file again skips entries already in the diary and says how many it
skipped. Two identical items in one file still count as two.

## Import a workout log

Settings → Import custom food data → **JSON** → **Import workouts (json)** →
pick the file → check the list → **Import**.

Use it when a workout wasn't tracked, or when the tracker's auto-detected
session is wrong or too thin. Each exercise becomes its own activity in the
diary, named with its details (for example
`Goblet squat (3x10 @ 35 lb)`).

```json
{
  "workouts": [
    {
      "id": "2026-12-04-gym",
      "date": "2026-12-04",
      "time": "16:50",
      "exercises": [
        {"name": "Treadmill incline walk", "details": "1 mi, 3.5 mph, 10%",
         "minutes": 20, "activity": "WALKING_TREADMILL"},
        {"name": "Goblet squat", "details": "3x10 @ 35 lb",
         "minutes": 10, "activity": "STRENGTH_TRAINING"},
        {"name": "Peloton core", "minutes": 10, "kcal": 40}
      ]
    }
  ]
}
```

| Field | Required | Meaning |
| --- | --- | --- |
| `exercises` | yes | In the order they were done. They are placed back to back from `time`. |
| `name`, `minutes` | yes (per exercise) | Exercise name and how long it took. |
| `details` | no | Sets, reps, weight, distance, pace. Shown after the name. |
| `kcal` | no | Energy for this exercise. Kept as written; never overridden by the tracker. |
| `activity` | no | Health Connect exercise type (`RUNNING`, `RUNNING_TREADMILL`, `WALKING_TREADMILL`, `STRENGTH_TRAINING`, `BIKING_STATIONARY`, `FLEXIBILITY`, …). Picks the MET value and icon. |
| `code`, `met` | no | A 2024 Compendium code, or a MET value, instead of `activity`. Default MET 4. |
| `date` | no | `YYYY-MM-DD`. Default today. |
| `time` | no | Start of the first exercise, `HH:MM`. Without it: the first tracker session that day, else 12:00. |
| `id` | no | Your own id for the workout. Re-importing the same id skips it. |
| `matchTracker` | no | `false` keeps the file away from tracker sessions. Default `true`. |

### How it combines with the tracker

* **Tracker session already in the app** (from the Health Connect workout
  import): any session overlapping the workout (±30 min) is replaced. Its
  calories are split across the exercises that have no `kcal`, in proportion
  to MET × minutes. The preview says how many sessions it replaces.
* **No tracker data yet**: exercises without `kcal` get a MET estimate
  (MET × your weight × hours). When the tracker's session arrives later, the
  Health Connect import folds its calories into those exercises instead of
  adding a separate session.
* Deleting an imported exercise works like deleting any activity.

## Generating the file with Claude

Ask Claude to turn a day (or a sheet of logged rows) into this format. A
prompt that works:

> Convert my food log for 2026-12-03 into the ONT Food Log JSON format
> (docs/food-log-import.md): one meal group per meal with date, mealType and
> time, one item per food with name, amount, unit, kcal, protein, carbs, fat
> and every micronutrient you know, as totals for the amount. Use the
> spreadsheet row id as `id`.

## Notes and limits

- Health Connect is Android only; on iOS the switch does not appear.
- Deleting an entry removes its Health Connect record. Deleting a whole
  profile or resetting data does not; remove those in Health Connect.
- This build uses stub keys for the upstream project's own food database
  server and crash reporting, which belong to the upstream project. Open Food
  Facts search and barcode scanning work normally.
