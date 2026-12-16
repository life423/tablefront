# Tablefront

## [Download the Windows app (.exe)](https://github.com/life423/tablefront/releases/download/v0.7.1-preview.1/Tablefront-Setup-v0.7.1.exe)

Run **Tablefront-Setup-v0.7.1.exe** once, choose **Install**, then **Play**. You can also open **Tablefront** from your desktop or Start menu. This **0.7.1 preview** adds automatic Windows updates to the unchanged **0.7.0 experimental playtest**; Unity is not required.

Future preview updates download in the background and install after the game closes. Your existing game remains playable offline. Installing 0.7.1 explicitly enables the **preview** update channel; older stable 0.2.1 installations are not silently upgraded into previews. See [automatic updates](Docs/AUTOMATIC_UPDATES.md).

GitHub's **Code → Download ZIP** and **Source code (zip)** options download project files. To play, use the Windows installer above.

A Windows tabletop RTS made in Unity. Command a miniature army in three-way skirmishes, or try Bridge Gambit against one opposing commander on a battlefield you can reshape.

The **0.7.0 playtest** adds **order planning and positional combat** to Bridge Gambit: preview real routes and formations, queue waypoints with Shift, use cover from its protected side, and rotate the crossing to approach a flank. Holding ROTARY restores bridge commands for either army. [Download the Windows installer](https://github.com/life423/tablefront/releases/download/v0.7.1-preview.1/Tablefront-Setup-v0.7.1.exe) or read the [mission notes](Docs/RELEASE_v0.7.0.md). The four normal battlefields, five-unit skirmish roster, six-step tutorial and ten control groups remain included. Stable 0.2.1 remains available while these experiments receive human playtesting.

**Windows PC comes first; tablet comes later.** The product plan is a paid Windows v1 with a free demo; pricing is undecided. The current preview is free to download. A tablet port, storefront and payment flow have not been implemented. See [product direction](Docs/PRODUCT_DIRECTION.md).

![Tablefront painted campaign board](Docs/Images/premium-battle-1280.png)

## Play

1. [Download the 0.7.1 Windows preview](https://github.com/life423/tablefront/releases/download/v0.7.1-preview.1/Tablefront-Setup-v0.7.1.exe).
2. Double-click **Tablefront-Setup-v0.7.1.exe** and choose **Install**.
3. Choose **Play** when installation finishes, or **Close** and open **Tablefront** later from the desktop icon or Start menu.
4. Choose the gold **Bridge Gambit · Try mission** action for the movable-bridge experiment. **Tutorial** teaches the basic controls. For a normal match, choose a battlefield using **Previous / Next**, then **Play vs AI**. **Watch AI battle** runs three neural commanders. After a normal match, **Next battlefield** starts a fresh battle on the next map.

The installer includes all the game files and creates desktop and Start menu shortcuts automatically. It installs for your Windows account without an administrator prompt. Install this version once to receive future preview updates through the same shortcuts; the Unity game remains 0.7.0. You can remove it through **Settings → Apps → Installed apps → Tablefront → Uninstall**.

Unity, the .NET SDK, an account, and an internet connection are not required to play. The small launcher uses the .NET Framework included with Windows. Installer build instructions are in [Installer/README.md](Installer/README.md).

**Click a blue unit** to select it, or choose a class or **Select whole army** below the table. Then **click ground to move** or **click an enemy to attack**. A normal move prioritizes travelling to its destination. For fighting along the way, press **A**, then click a destination. Keep troops inside a beacon's ring to capture it. Normal skirmishes end at **350 points** or when both enemy headquarters fall. Bridge Gambit instead requires **45 seconds of continuous control of the enemy depot**, or destroying its single enemy HQ.

Prefer the older stable build? [Download 0.2.1](https://github.com/life423/tablefront/releases/download/v0.2.1/Tablefront-Setup-v0.2.1.exe). Its controls differ: right-click gives orders, 1/2/3 recruit and Tab switches the commander. The controls below describe 0.7.0.

## Controls

| Input | Action |
| --- | --- |
| Left-click a blue unit / drag a box | Select your units |
| Double-click a blue unit | Select visible friendly troops of the same class |
| Left-click ground / enemy with troops selected | Move in formation / attack that enemy |
| A, then click ground | Attack-move: advance and engage along the route |
| S / H | Stop / hold position and fire without pursuing |
| Scouts / Rifles / Tanks / Gunners / Artillery buttons | Select that troop class |
| Recruit buttons | Buy reinforcements at your HQ |
| Shift + select | Add or remove units from the selection |
| Shift + ground / enemy order | Queue the next movement or focus attack; release Shift to replace the plan |
| Move button | Choose a destination, including ground beneath a friendly unit; Escape cancels |
| Right-click ground / enemy | Alternative move / attack |
| Select whole army / Ctrl+A | Select your whole army |
| Ctrl+0–9 | Save or replace that control group with the selected units |
| Shift+0–9 | Add selected units to that control group |
| 0–9 | Select a saved control group |
| Double-tap 0–9 | Select the group and center the camera on it |
| Z / X / C | Recruit Scout / Rifle / Tank at your HQ |
| V / B | Recruit Gunner / Artillery at your HQ |
| R / Open crossing button | Request the other bridge route in Bridge Gambit; no troop selection required |
| Arrow keys | Pan the camera |
| Mouse wheel | Zoom |
| Q / E | Rotate the view |
| Middle mouse drag | Pan with the mouse |
| Home | Focus your HQ |
| F | Focus the current HQ/beacon alert |
| Let AI play / Take control button | Explicitly hand over / reclaim command |
| Tab / Shift+Tab | Focus the next / previous visible UI control |
| Enter | Activate the focused button |
| Space / Escape | Pause; Escape first cancels an armed order, and Space activates a focused UI control instead |
| Help / F1 | Open Help during a battle |
| F11 | Toggle fullscreen |

Recruitment shares a short cooldown; each army can field **26 units**. Bridge Gambit uses Scouts, Rifles and Tanks; the extra two classes remain available in normal skirmishes. If your HQ falls in a normal skirmish, you can watch the remaining armies or restart; losing it in Bridge Gambit ends that mission. Switching away from the game pauses the match and any bridge movement. Help includes volume and reduced-motion settings. Camera panning uses the arrow keys or middle drag so A and S remain available for army commands.

To split your infantry into squads, drag-select some Rifles and press **Ctrl+1**. Select another squad and press **Ctrl+2**. Press **1** or **2** to select those squads later; **Shift+1** adds the current selection to group 1. Named class buttons select a whole troop class. Numbers select saved groups. You can play without shortcuts; **Help → Keyboard shortcuts** lists the optional controls.

## Battlefields and units

Choose any of four skirmish maps from the title screen. These are distinct battle layouts with the same victory rules, rather than chapters of a story campaign.

| Battlefield | Main difference |
| --- | --- |
| Greenfield | The original balanced meadow and tutorial layout |
| Ridgeway | Widely spaced objectives and longer reinforcement routes |
| Dust Basin | Central objectives and a compact battle line |
| River Crossing | Rotated approaches around three shallow, passable fords |

| Unit | Credits | Role |
| --- | ---: | --- |
| Scout | 55 | Fast movement and faster capture |
| Rifle | 85 | Flexible infantry; takes 35% less damage in marked cover |
| Tank | 170 | Durable armour, anti-tank gun and light splash |
| Gunner | 115 | Sustained anti-infantry fire; weak against tanks |
| Artillery | 190 | Long-range splash; slow and fragile, with a 4.5-unit firing dead zone |

All factions start with the same original six-unit army. Gunners and Artillery are paid reinforcements. The [expanded rules](Docs/EXPANDED_SKIRMISH_RULES.md) document exact mechanics and verification.

## Bridge Gambit

![Real route and formation preview in Bridge Gambit](Docs/Images/maneuver-formation-1280.png)

Start this separate experiment from **Bridge Gambit · Try mission** on the title. You command COBALT against EMBER with Scouts, Rifles and Tanks. Capture and continuously control **EMBER DEPOT for 45 seconds**, or destroy the enemy HQ. An enemy recapture attempt resets your hold timer; EMBER follows the same objective against your depot.

The river blocks movement away from the physical bridge. Stone screens on the banks block movement and shots. Each side starts one of its three Rifles in forward cover; cover protects against attacks from its marked front, and side/rear shots bypass that reduction. The North landing approaches the cover front; the South landing allows a route around the stone screen to the rear. Both armies use the same geometry and damage rules.

Use **Open North/South crossing · R**, or press **R**, to request the other route. Hover or focus the button to inspect the alternate landing without spending a command. Each side starts with **three commands**, a **20-second personal cooldown**, and the same **eight-second docking grace**. Holding ROTARY uncontested for **20 seconds** restores one command, capped at three; a contest or enemy capture attempt resets recharge progress. A **three-second warning** precedes a **two-second rotation**. New arrivals wait on their bank while riders travel with the bridge and retain their plans. The warning identifies the actor.

Select troops and hover ground to inspect their real routes and formation destinations. Gold shows a proposed order; blue shows selected troops' accepted plans. **Shift-click** adds the next waypoint, while an ordinary click replaces the plan. Each troop can queue 12 pending orders. **Stop** clears them. A closed bridge shows a waiting route ending safely on the bank. These planning controls also work on ordinary maps, which retain their original cover and visibility rules. See [planning controls](Docs/TACTICAL_CONTROLS.md) and [current tactical rules](Docs/TACTICAL_RULES.md).

**Retry Bridge Gambit** resets the mission and preserves the normal map choice. The existing neural commander is still frozen; its separate bridge route-cost controller follows the shared rules. No new training ran. Human comprehension, fun and ideal balance remain to be tested.

## Tutorial

Choose **Tutorial** on the title screen, **Start tutorial** in Help, or **Tutorial** while paused. Gold markers and one instruction at a time guide you through selecting troops, moving, capturing WEST, recruiting rifles, destroying a practice target and protecting rifles in cover. Each task waits for the action to happen in the real simulation.

Practice always uses Greenfield, independently of your selected battle map. It has no opposing commander activity or score victory pressure. The attack target stays still and does not fire. Destroying it completes step 5, including when your troops fire automatically. **Show target** recenters the view; **Restart tutorial** starts the lesson over; **Exit tutorial** returns to the title. After step 6, **Play a battle** starts a fresh normal match on the selected battlefield. See the [tutorial guide](Docs/CONTROLS_TUTORIAL.md).

## Neural commanders

The opponents use a **40 → 32 tanh → 10 softmax** neural policy trained by **Proximal Policy Optimization (PPO)**. It learned through **2,048 three-faction self-play episodes**, sampling **726,762 decisions**. All factions share the trained weights with independent random streams.

The network chooses capture, assault, defense, recruitment and whether to keep current orders. Movement, targeting, firing, damage, capture and economy follow the same game rules for players and AI. There is no scripted strategic fallback. The policy is **frozen during gameplay**.

**No new training was run for 0.5.0 or 0.7.0.** In normal skirmishes, an explicit recruitment-role adapter gives the neural commanders access to Gunners and Artillery through their existing infantry/heavy recruitment choices. Gunners aggregate into the existing infantry observation and Artillery into heavy units. In Bridge Gambit, a separate route-cost controller can spend the enemy's bridge commands when a change would shorten its existing cross-bank orders. These adapters are game logic, not newly learned unit selection or bridge tactics. The old weights have not learned the new maps, counters or mission objective. Training and CudaRL integration remain paused.

Historical held-out evaluation on the original roster rotated the trained agent through all three starting positions:

| Matchup | Trained agent wins |
| --- | --- |
| Against two random-action opponents | 95 / 120 |
| Against two untouched, untrained neural opponents | 99 / 120 |
| Untrained-versus-random control | 36 / 120 |

Those results show improvement over the original baselines, not expert RTS play or proven balance for the expanded roster. New frozen-inference checks completed **24/24 matches across the four maps** with no timeout or invalid state; these establish liveness, not difficulty or human fun. The [training guide](Training/README.md), [historical evaluation](Training/unity-trained/evaluation.json), [expanded rules](Docs/EXPANDED_SKIRMISH_RULES.md) and [validation notes](Docs/VALIDATION.md) describe the method and limits.

## Graphics

The visual playtest keeps **Unity 6.6 / URP 17.6** and the existing native-display, supersampling, MSAA and sharp-overlay configuration. Custom miniature meshes, surface maps, continuous terrain, articulated motion and studio reflections establish the tabletop look. The expanded roster adds distinct models and physical class marks. Stronger selection/hover rings, contextual health bars, incoming-hit feedback and curved artillery traces improve combat readability. All art remains runtime-generated; it introduces no external asset purchases or new packages, and does not use ray tracing or baked GI. See [art direction](Docs/ART_DIRECTION.md) and [the visual update](Docs/PREMIUM_TABLETOP.md). The historical [0.5.0 30-second native sample](TestResults/expanded-native-benchmark.json) averaged 143.7 FPS at 2560×1440 on the RTX 5070 with 1.5× supersampling and 8× MSAA; it does not measure Bridge Gambit, maximum-army load or VRAM use.

## Edit or train

Open the project in **Unity 6000.6.10f1** using Unity Hub. The project uses **URP 17.6**, the Input System, Cinemachine, and TextMeshPro/uGUI.

| Location | Contents |
| --- | --- |
| `Assets/Scenes/Tablefront.unity` | Entry scene |
| `Assets/Scripts` | Runtime game and simulation |
| `Assets/Resources/commander-policy.json` | Shipped neural policy |
| `Training` | PPO trainer, checkpoint, metrics, and instructions |
| `AgentScripts` | Editor construction and verification tools |
| `Docs` | Art direction and verification records |

Training is optional. The small CPU trainer uses **.NET SDK 9.0.304** and the installed Unity Editor's math assembly. It compiles the exact `Assets/Scripts/BattleSimulation.cs` used by the game. The Windows build script currently assumes standard tool installation paths; update those paths if your installations differ. See [Training/README.md](Training/README.md) to reproduce or continue training, then replace the Resources policy and rebuild to play with new weights.
