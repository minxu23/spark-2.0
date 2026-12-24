// Runs before the page is drawn, so that the chosen look is there from the start. The choice is made in comfort.js.
try {
  const look = localStorage.getItem("spark.look");
  if (look === "light" || look === "dark") document.documentElement.dataset.look = look;
} catch { /* Without storage the look follows the system. */ }
