import { createRoot } from "react-dom/client";
import "vyuha-ui/styles.css";
import { App } from "./App";
import { tauriHost } from "./host";

createRoot(document.getElementById("root")!).render(<App host={tauriHost} />);
