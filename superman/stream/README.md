# Custom animations

No custom clips ship with this resource. Without them, the clips listed in
`Config.Animations` (vanilla GTA V animations) are used.

The original mod's `.zcd` animation files belong to a different game's format.
They cannot be used here, and renaming them will not work.

## Swapping a vanilla clip

Change `dict` and `anim` for the state in `Config.Animations` in `config.lua`.
`/smgood` (while `/smdebug` is on) prints a ready-to-paste line.

## Adding your own clips

1. Author the clip for the GTA V ped skeleton (for example in Blender with
   Sollumz) and export it as a `.ycd` clip dictionary.
2. Name both the file and the clip inside it `superman_<state>`. For example,
   `superman_hover.ycd` holds a clip called `superman_hover`.
3. Put the file in this `stream/` folder. FiveM streams it automatically.
4. In `config.lua`, set `Config.CustomAnims = true`.
5. Restart the resource (`ensure superman`).

A name with no file keeps its vanilla clip, so you can add one clip at a time.

## Looping poses

`takeoff`, `hover`, `fly_slow`, `fly_fast`, `fly_hyper`, `brake`, `lean_left`,
`lean_right`, `lean_up`, `lean_down`, `laser_ground`, `laser_hover`,
`laser_fly`, `super_run`, `land`, `stance`, `charge`, `carry`, `lift`,
`gentle`, `tackle`, `drag`

## One-shot clips

`punch1`, `punch2`, `punch3`, `uppercut`, `throw`, `throwCar`, `snap`,
`snapped`, `jab`, `jabbed`, `held`, `slap`

The names are case sensitive as written (`superman_throwCar`). `held` loops
until the ped is released.

## Orientation

Set `prone = true` on a state whose clip already lies flat (belly down, head
forward) on an upright ped. Leave it `false` for upright clips; the script tilts
those itself. Small corrections go in `pitchOffset`, `rollOffset` and
`yawOffset`.
