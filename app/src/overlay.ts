/** Draws the zones the app sends during a drag: each a rectangle in fractions of the window, one of them under the pointer. */
import { listen } from "@tauri-apps/api/event";
import { drawZones, type Zones } from "./zones";

const root = document.getElementById("zones")!;
void listen<Zones | null>("zones", (event) => drawZones(root, event.payload));
