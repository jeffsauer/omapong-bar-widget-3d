import QtQuick
import QtMultimedia
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Balance.js" as Balance

// The 3D Pong playfield, hosted by Panel.qml in its game window.
//
// The playfield is a court running along the Z axis, drawn as a
// perspective-projected trapezoid: the user defends the FRONT of the court
// (near, wide, bottom of the screen) and the computer defends the BACK
// (far, narrow, at the horizon) — the same Pong rules as the 2D game, with
// the court rotated 90 degrees so the ball travels front to back while the
// paddles sweep the lateral axis.
//
// The projection is deliberately cheap: no GPU 3D, no models — the court,
// grid, paddles, ball shadows and the on-floor wordmark are painted on one
// Canvas from simple scale math, which keeps the whole game inside a bar
// popout: the sky is a flat gradient, the floor a gradient trapezoid with
// depth grid lines, the paddles squat at their ends like rims, and the ball
// is a small circle that shrinks with distance and casts a flat shadow.
//
// Everything visual comes from qs.Commons.Color, so the game follows the
// live Omarchy theme the moment the theme changes.
//
// Controls:
//   click           pause / resume
//   Space           serve during standby; pause / resume in a rally;
//                   restart once the round is over
//   A / D or Left / Right   move the near (user) paddle along the court
//   M           mute / unmute sound effects
//   Escape          mid-round, raises a confirmation dialog to quit the game
Item {
  id: game

  // Set by the host: the window is on screen, so the loop may run.
  property bool active: false

  signal escapeRequested()

  // The item KeyboardPanel should force active focus onto when the panel
  // opens. Must be the input layer itself: forceActiveFocus lands on the
  // target item, and only the layer carries the Keys handlers.
  readonly property Item inputTarget: inputLayer

  function requestInputFocus() {
    inputLayer.forceActiveFocus()
  }

  property int playerScore: 0
  property int aiScore: 0
  property int totalScore: playerScore + aiScore
  property int rallyCount: 0
  property bool gameOver: false

  // Leaving mid-round is a deliberate act, so Escape asks first.
  property bool abandonPrompt: false

  // A round waits for the player. Opening the window, losing focus, or hiding
  // it all land here, so resuming is always a deliberate click.
  property bool paused: true

  // False until the ball has actually been in play this round.
  property bool roundStarted: false

  // The wordmark is the round's opening impression, and it retires through
  // whichever door comes first: the first ball served, or the click that
  // lifts the "click to begin" card.
  property bool introCleared: false

  function togglePause() {
    if (game.gameOver)
      return

    game.paused = !game.paused

    if (!game.paused)
      beginPlay()
  }

  // Serve standby: no ball is in play, both paddles are free to move, and
  // the serve belongs to the server — "player" launches it with space, the
  // machine serves on its own once its paddle reaches its mark.
  property bool waitingToServe: false
  property real aiServeTarget: 0
  property int aiServeDelay: 25

  function setOpeningPaddles() {
    playerCenterX = courtWidth / 2
    aiCenterX = courtWidth / 2
  }

  function enterServeWait() {
    waitingToServe = true
    if (!lastLoser)
      server = Math.random() < 0.5 ? "player" : "ai"
    else
      server = lastLoser
    aiServeTarget = courtWidth / 2
      + (Math.random() * 2 - 1) * (courtWidth / 2 - paddleHeight / 2 - ballRadius)
    aiServeCount = aiServeDelay
  }

  function serveNow() {
    if (!waitingToServe)
      return

    waitingToServe = false
    serveBall()
  }

  function pauseGame() {
    game.paused = true
    game.clearHeldKeys()
  }

  function scorePause() {
    enterServeWait()
    clearHeldKeys()
  }

  function beginPlay() {
    game.clearHeldKeys()
    game.introCleared = true
    Qt.callLater(game.requestInputFocus)
  }

  property bool leftPressed: false
  property bool rightPressed: false

  // Sound. The game always opens muted.
  property bool muted: true

  onActiveChanged: if (!active) pauseGame()
  function clearHeldKeys() {
    game.leftPressed = false
    game.rightPressed = false
  }

  // Field size (the full game area) and the court within it.
  property int margin: 26

  // The court runs along the Z axis: `worldDepth` world units of depth from
  // the near (user) end to the far (machine) end, and `courtWidth` units of
  // lateral width. The world is deliberately decoupled from the screen: the
  // projection maps it onto the trapezoid, which is what gives the court its
  // three-dimensional read without any GPU 3D at all.
  property int worldDepth: 1080
  property int courtWidth: 820

  property int ballRadius: 11
  property int paddleHeight: 100   // lateral extent of a paddle, world units
  property int paddleDepth: 30     // paddle slab depth, world units
  property int winScore: 11

  // The match names: the user on this machine plays the near end, and the
  // machine takes the far end. The username comes from the shell's
  // environment; the hostname comes from /etc/hostname.
  property string machineName: Quickshell.env("HOSTNAME")

  readonly property string playerName: Quickshell.env("USER") || Quickshell.env("LOGNAME") || "you"
  readonly property string aiName: machineName || "ai"

  FileView {
    id: machineFile

    path: "/etc/hostname"
    watchChanges: false
    printErrors: false
    onLoaded: {
      var name = String(text() || "").trim().split(".")[0]
      if (name && !game.machineName)
        game.machineName = name
    }
  }

  // Difficulty tuning constants. Raise for a harder game, lower for easier.
  property real baseBallSpeed: 6.0
  property real maxBallSpeed: 14.5
  property real basePlayerSpeed: 7.5
  property real baseAISpeed: 4.2

  // The machine's returns come off its paddle softer than the player's.
  property real machineHitScale: 0.83

  // The balance line: the share of the points the game hands the player.
  property real playerRallyTarget: 0.6

  // Rubber-band (catch-up) tuning.
  property real gapSpeedStep: 0.55
  property real baseAimWobble: 34
  property real gapAimStep: 14
  property real minAimWobble: 14
  property real maxAimWobble: 90
  property real rallyAimStep: 0.75
  property real gapPaddleStep: 16
  property real maxGapPaddle: 80
  property int gapServeAt: 2
  property real gapServeStep: 2

  // Who lost the rally that just ended: "player", "ai", or "".
  property string lastLoser: ""

  // Which side serves the standby ball.
  property string server: ""
  property int aiServeCount: 0

  // The distance from the balance line, in points.
  readonly property real scoreGap: (aiScore - playerScore)
    + (2 * playerRallyTarget - 1) * totalScore

  // The player paddle's lateral extent: the base paddle plus the stretch
  // earned while behind the line.
  readonly property real playerReach: paddleHeight
    + Math.min(maxGapPaddle, Math.max(0, scoreGap - 1) * gapPaddleStep)

  readonly property color fieldSurface: Commons.Color.background.darker(1.18)
  readonly property color plateSurface: Commons.Color.background.darker(1.7)

  function labelColor(surface, want) {
    return Balance.labelColor(Commons.Color.muted, Commons.Color.foreground,
      surface, want)
  }

  readonly property color plateLabelColor: labelColor(plateSurface, 5.0)
  readonly property color fieldLabelColor: labelColor(fieldSurface, 5.0)

  // The player paddle's lateral position; the catch-up stretch grows it
  // evenly left and right instead of dragging it along by its leading edge.
  property real playerCenterX: courtWidth / 2

  // The machine paddle's lateral position.
  property real aiCenterX: courtWidth / 2

  // How far off the machine's aim drifts, re-rolled at each serve.
  property real aiAimOffset: 0

  // Every ball in play, in world coordinates: live objects, each carrying
  // its own lateral/depth position and velocity.
  property var balls: []
  property int ballSpawnHits: 15
  property int maxBalls: 6

  // Resizing the window changes the court, so keep the ball and both paddles
  // inside it.
  onWidthChanged: fitToField()
  onHeightChanged: fitToField()

  function fitToField() {
    for (var i = 0; i < game.balls.length; i += 1) {
      var b = game.balls[i]
      b.posX = clamp(b.posX, ballRadius, Math.max(ballRadius, courtWidth - ballRadius))
      b.posZ = clamp(b.posZ, ballRadius, Math.max(ballRadius, worldDepth - ballRadius))
    }

    playerCenterX = clamp(playerCenterX, playerReach / 2,
      Math.max(playerReach / 2, courtWidth - playerReach / 2))
    aiCenterX = clamp(aiCenterX, paddleHeight / 2,
      Math.max(paddleHeight / 2, courtWidth - paddleHeight / 2))
  }

  // ----------------------------------------------------------------------
  // Court layout — the projection the whole scene hangs off
  // ----------------------------------------------------------------------
  //
  // The court is a trapezoid drawn on the screen: wide and near at the
  // bottom (the user's side), narrow and far at the top (the machine's
  // side). Every world point maps onto it by a simple scale/translate
  // rule — the same rule for every depth, which is what makes the world
  // read as three-dimensional:
  //
  //   scale(z) = CAM / (CAM + t)   where t = z / worldDepth
  //   courtY(z) = horizonY + (courtBottomY - horizonY) * scale(z)
  //   courtHalfX(z) = courtNearHalf * scale(z)
  //   courtX(x, z) = centerX + ((x / courtWidth) - 0.5) * 2 * courtHalfX(z)
  //
  // The camera distance CAM is tuned so the far edge of the court shrinks
  // to roughly 30% of its near width.
  readonly property real fieldWidth: game.width - 2 * game.margin
  readonly property real fieldHeight: game.height - 2 * game.margin
  readonly property int horizonY: game.margin + Math.round(fieldHeight * 0.20)
  readonly property int courtBottomY: game.height - game.margin - 24
  readonly property int courtTopY: horizonY + Math.round((courtBottomY - horizonY) * 0.30)
  readonly property int courtCenterX: Math.round(game.width / 2)
  readonly property int courtNearHalf: Math.round(fieldWidth * 0.47)

  function clamp(v, a, b) {
    return Math.max(a, Math.min(b, v))
  }

  function depthT(z) {
    return clamp(z / worldDepth, 0, 1)
  }

  function scaleZ(z) {
    var t = depthT(z)
    return 0.4286 / (0.4286 + t)
  }

  function courtY(z) {
    return horizonY + (courtBottomY - horizonY) * scaleZ(z)
  }

  function courtX(x, z) {
    var hw = courtNearHalf * scaleZ(z)
    return courtCenterX + ((x / courtWidth) - 0.5) * 2 * hw
  }

  // Where the court's near and far edges sit on the screen.
  readonly property var courtBottomLeft: [courtX(0, 0), courtBottomY]
  readonly property var courtBottomRight: [courtX(courtWidth, 0), courtBottomY]
  readonly property var courtTopLeft: [courtX(0, worldDepth), courtTopY]
  readonly property var courtTopRight: [courtX(courtWidth, worldDepth), courtTopY]

  // The scoreboard plate and the floor's sky/court are drawn in this one
  // canvas; everything below it is painted by it as well.

  // ----------------------------------------------------------------------
  // Visual layout
  // ----------------------------------------------------------------------

  // Click anywhere to pause or resume. Declared under the scene.
  MouseArea {
    id: clickLayer

    anchors.fill: parent
    acceptedButtons: Qt.LeftButton
    cursorShape: game.paused && !game.gameOver && !game.abandonPrompt
      ? Qt.PointingHandCursor : Qt.ArrowCursor
    onClicked: game.togglePause()
  }

  // The full scene: sky, court, grid, walls, wordmark, paddles, balls.
  Canvas {
    id: sceneCanvas

    anchors.fill: parent
    antialiasing: true

    // 0.25..0.7 — drives the standby serve ghost's opacity. A plain
    // property, animated by the SequentialAnimation further down.
    property real ghostAlpha: 0.55

    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()

      // -- Sky: a subtle gradient hanging above the court.
      var skyH = courtTopY - game.margin
      if (skyH < 0) skyH = 0
      if (skyH > 0) {
        var sky = ctx.createLinearGradient(0, game.margin, 0, courtTopY)
        sky.addColorStop(0, Qt.rgba(Commons.Color.background.r,
          Commons.Color.background.g,
          Commons.Color.background.b, 0))
        sky.addColorStop(1, Qt.rgba(Commons.Color.background.darker(1.12).r,
          Commons.Color.background.darker(1.12).g,
          Commons.Color.background.darker(1.12).b, 0.55))
        ctx.fillStyle = sky
        ctx.fillRect(game.margin, game.margin, game.width - 2 * game.margin, skyH)
      }

      // -- Court surface: trapezoid, gradient far-to-near.
      var cBL = game.courtBottomLeft
      var cBR = game.courtBottomRight
      var cTL = game.courtTopLeft
      var cTR = game.courtTopRight

      var floor = ctx.createLinearGradient(0, game.courtTopY, 0, game.courtBottomY)
      floor.addColorStop(0, Qt.rgba(Commons.Color.background.darker(1.42).r,
        Commons.Color.background.darker(1.42).g,
        Commons.Color.background.darker(1.42).b, 1))
      floor.addColorStop(1, Qt.rgba(Commons.Color.background.darker(1.30).r,
        Commons.Color.background.darker(1.30).g,
        Commons.Color.background.darker(1.30).b, 1))
      ctx.beginPath()
      ctx.moveTo(cBL[0], cBL[1])
      ctx.lineTo(cBR[0], cBR[1])
      ctx.lineTo(cTR[0], cTR[1])
      ctx.lineTo(cTL[0], cTL[1])
      ctx.closePath()
      ctx.fillStyle = floor
      ctx.fill()

      // -- Depth grid lines (perpendicular to the court direction).
      var depthStep = game.worldDepth / 9
      ctx.lineWidth = 1
      for (var i = 1; i < 9; i = i + 1) {
        var gz = depthStep * i
        var s = game.scaleZ(gz)
        var gy = game.courtY(gz)
        var gl = game.courtX(0, gz)
        var gr = game.courtX(game.courtWidth, gz)
        ctx.strokeStyle = Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g,
          Commons.Color.muted.b, 0.06 + 0.16 * s)
        ctx.beginPath()
        ctx.moveTo(gl, gy)
        ctx.lineTo(gr, gy)
        ctx.stroke()
      }

      // -- Lateral grid lines (parallel to the court direction).
      for (var k = 1; k < 8; k = k + 1) {
        var gx = (game.courtWidth / 8) * k
        var gl0 = game.courtX(gx, 0)
        var gl1 = game.courtX(gx, game.worldDepth)
        ctx.strokeStyle = Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g,
          Commons.Color.muted.b, 0.10)
        ctx.beginPath()
        ctx.moveTo(gl0, game.courtBottomY)
        ctx.lineTo(gl1, game.courtTopY)
        ctx.stroke()
      }

      // -- Center line along the court's axis (the same role as the 2D court's centre line).
      var midZ = game.worldDepth / 2
      var midS = game.scaleZ(midZ)
      ctx.strokeStyle = Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g,
        Commons.Color.muted.b, 0.35 + 0.25 * midS)
      ctx.lineWidth = Math.max(1.5, 3 * midS)
      ctx.beginPath()
      ctx.moveTo(game.courtX(0, midZ), game.courtY(midZ))
      ctx.lineTo(game.courtX(game.courtWidth, midZ), game.courtY(midZ))
      ctx.stroke()

      // -- Side walls (low rims along the court edges).
      // Left wall band.
      var wlH = 16
      var wlTop = 5
      ctx.beginPath()
      ctx.moveTo(cBL[0], cBL[1])
      ctx.lineTo(cTL[0], cTL[1])
      ctx.lineTo(cTL[0], cTL[1] - wlTop)
      ctx.lineTo(cBL[0], cBL[1] - wlH)
      ctx.closePath()
      ctx.fillStyle = Qt.rgba(Commons.Color.background.darker(1.55).r,
        Commons.Color.background.darker(1.55).g,
        Commons.Color.background.darker(1.55).b, 1)
      ctx.fill()
      ctx.strokeStyle = Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g,
        Commons.Color.muted.b, 0.55)
      ctx.lineWidth = 1.5
      ctx.beginPath()
      ctx.moveTo(cBL[0], cBL[1] - wlH)
      ctx.lineTo(cTL[0], cTL[1] - wlTop)
      ctx.stroke()
      // Right wall band.
      ctx.beginPath()
      ctx.moveTo(cBR[0], cBR[1])
      ctx.lineTo(cTR[0], cTR[1])
      ctx.lineTo(cTR[0], cTR[1] - wlTop)
      ctx.lineTo(cBR[0], cBR[1] - wlH)
      ctx.closePath()
      ctx.fillStyle = Qt.rgba(Commons.Color.background.darker(1.55).r,
        Commons.Color.background.darker(1.55).g,
        Commons.Color.background.darker(1.55).b, 1)
      ctx.fill()
      ctx.beginPath()
      ctx.moveTo(cBR[0], cBR[1] - wlH)
      ctx.lineTo(cTR[0], cTR[1] - wlTop)
      ctx.stroke()

      // -- The wordmark painted on the floor of the court.
      if (!game.roundStarted && !game.introCleared && !game.gameOver) {
        paintLogo(ctx)
      }

      // -- Paddles.
      paintPaddle(ctx, game.aiCenterX, game.worldDepth - game.paddleDepth, true)
      paintPaddle(ctx, game.playerCenterX, 0, false)

      // -- Balls, with flat shadows on the floor.
      for (var j = 0; j < game.balls.length; j += 1) {
        var b = game.balls[j]
        paintBall(ctx, b.posX, b.posZ)
      }

      // -- Serve ghost: the player's standby serve resting against the paddle.
      if (game.waitingToServe && !game.gameOver && game.server === "player") {
        paintBall(ctx, game.playerCenterX, 26, true)
      }

      // Keep the canvas in sync: the pulse animation below drives ghostAlpha.
    }

    // Paddle slab painted as a band spanning z0..z1 at the lateral span given.
    function paintPaddle(ctx, center, z0, isAI) {
      var reach = isAI ? game.paddleHeight : game.playerReach
      var z1 = z0 + game.paddleDepth
      var half = reach / 2

      // The four corners of the slab, projected onto the court.
      var pxl = game.courtX(center - half, z0)
      var pxr = game.courtX(center + half, z0)
      var pxl2 = game.courtX(center - half, z1)
      var pxr2 = game.courtX(center + half, z1)
      var y0 = game.courtY(z0)
      var y1 = game.courtY(z1)

      var base = isAI ? Commons.Color.urgent : Commons.Color.accent
      var top = base.darker(0.72)

      // The slab body.
      ctx.beginPath()
      ctx.moveTo(pxl, y0)
      ctx.lineTo(pxr, y0)
      ctx.lineTo(pxr2, y1)
      ctx.lineTo(pxl2, y1)
      ctx.closePath()
      var bodyGrad = ctx.createLinearGradient(0, y1, 0, y0)
      bodyGrad.addColorStop(0, Qt.rgba(base.r, base.g, base.b, 1))
      bodyGrad.addColorStop(1, Qt.rgba(top.r, top.g, top.b, 1))
      ctx.fillStyle = bodyGrad
      ctx.fill()

      // A lit rim line along the edge that faces the viewer — the near
      // edge (smaller z) of the slab, whichever end the paddle defends.
      var litEdgeY = y0
      var litLeft = pxl
      var litRight = pxr
      ctx.strokeStyle = Qt.hsla(base.hslHue, base.hslSaturation,
        Math.min(0.92, base.hslLightness + 0.28), isAI ? 0.85 : 1.0)
      ctx.lineWidth = Math.max(1.5, 2.4 * game.scaleZ((z0 + z1) / 2))
      ctx.beginPath()
      ctx.moveTo(litLeft, litEdgeY)
      ctx.lineTo(litRight, litEdgeY)
      ctx.stroke()

      // A soft shadow where the paddle meets the floor.
      ctx.beginPath()
      ctx.ellipse((pxl + pxr) / 2, y0, Math.abs(pxr - pxl) / 2,
        Math.max(2, 4 * game.scaleZ(z0)), 0, 0, 2 * Math.PI)
      ctx.fillStyle = Qt.rgba(0, 0, 0, 0.28)
      ctx.fill()
    }

    // A ball and its flat shadow.
    function paintBall(ctx, x, z, ghost) {
      var t = game.scaleZ(z)
      var r = game.ballRadius * t
      var cx = game.courtX(x, z)
      var cy = game.courtY(z)

      // Flat shadow on the floor.
      ctx.beginPath()
      ctx.ellipse(cx, cy + r * 0.28, r * 0.95, r * 0.30, 0, 0, 2 * Math.PI)
      ctx.fillStyle = ghost ? Qt.rgba(0, 0, 0, 0.18) : Qt.rgba(0, 0, 0, 0.30)
      ctx.fill()

      // Ball body.
      ctx.beginPath()
      ctx.arc(cx, cy - r * 0.62, r, 0, 2 * Math.PI)
      ctx.fillStyle = ghost ? Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g, Commons.Color.muted.b, sceneCanvas.ghostAlpha)
        : Qt.rgba(Commons.Color.foreground.r, Commons.Color.foreground.g, Commons.Color.foreground.b, 1)
      ctx.fill()

      if (!ghost) {
        // Sheen.
        ctx.beginPath()
        ctx.arc(cx - r * 0.32, cy - r * 0.94, r * 0.34, 0, 2 * Math.PI)
        ctx.fillStyle = Qt.rgba(1, 1, 1, 0.55)
        ctx.fill()
      }
    }

    function paintLogo(ctx) {
      // The OMAPONG3D wordmark painted on the floor of the court, in the
      // 2D-grid pixel style of the original — every cell is a small quad
      // projected onto the floor, so the word reads as painted on the track.
      var word = "OMAPONG3D"
      var font = {
        O: ["01110", "10001", "10001", "10001", "01110"],
        M: ["10001", "11011", "10101", "10101", "10001"],
        A: ["01110", "10001", "11111", "10001", "10001"],
        P: ["11110", "10001", "11110", "10000", "10000"],
        N: ["10001", "11001", "10101", "10011", "10001"],
        G: ["01110", "10000", "10011", "10001", "01110"],
        "3": ["01110", "00001", "01110", "00001", "01110"],
        D: ["11110", "10001", "10001", "10001", "11110"]
      }

      // Place the word as a band across the court, on the floor near the
      // player end — a painted stadium logo. The cell size is the largest
      // that keeps the word inside the court's near half-width.
      var zLogo0 = 130
      var zLogo1 = 250
      var band = zLogo1 - zLogo0

      var totalCols = word.length * 5 + (word.length - 1)
      var cell = Math.min(20, Math.floor((game.courtWidth * 0.80) / totalCols))
      var grid = []
      var col = 0
      for (var i = 0; i < word.length; i = i + 1) {
        var glyph = font[word[i]]
        for (var r = 0; r < 5; r = r + 1) {
          for (var g = 0; g < 5; g = g + 1) {
            if (glyph[r][g] === "1")
              grid.push({ c: col + g, r: r })
          }
        }
        col += 5
        if (i < word.length - 1) col += 1
      }

      var wordWorldWidth = totalCols * cell
      var wordWorldHeight = 5 * cell
      var wordLat0 = (game.courtWidth - wordWorldWidth) / 2
      var zBase = zLogo0 + (band - wordWorldHeight) / 2

      // Paint each lit cell as a quad on the floor, graded bright-to-dark
      // top to bottom like the 2D logo. The glyph rows run bottom-to-top
      // with depth: row 4 (the bottom of the letter) sits nearer the player
      // at the bottom of the screen, row 0 (the top) toward the horizon, so
      // the word reads upright to the player behind the paddle.
      for (var k = 0; k < grid.length; k = k + 1) {
        var cellW = cell
        var cellH = cell
        var xw = wordLat0 + grid[k].c * cellW
        var zw = zBase + (4 - grid[k].r) * cellH

        var s = game.scaleZ(zw)
        var hi = 0.88
        var lo = 0.30
        var light = hi + (lo - hi) * (grid[k].r / 4)
        var p = game.courtX(xw, zw)
        var p2 = game.courtX(xw + cellW, zw)
        var p3 = game.courtX(xw + cellW, zw + cellH)
        var p4 = game.courtX(xw, zw + cellH)
        var y0 = game.courtY(zw)
        var y1 = game.courtY(zw + cellH)

        ctx.beginPath()
        ctx.moveTo(p, y0)
        ctx.lineTo(p2, y0)
        ctx.lineTo(p3, y1)
        ctx.lineTo(p4, y1)
        ctx.closePath()

        // A soft, muted fill — the word reads as paint, not as a decoration.
        var base = Qt.hsla(Commons.Color.foreground.hslHue, Commons.Color.foreground.hslSaturation,
          light, 0.82)
        ctx.fillStyle = base
        ctx.fill()
      }
    }

    // Keep the scene in sync when the world state moves.
  }

  // Pulse the standby serve ghost between 0.25 and 0.7 while it rests.
  SequentialAnimation {
    id: ghostPulse

    property real value: 0.7
    running: game.waitingToServe && !game.gameOver && game.server === "player"

    NumberAnimation {
      target: ghostPulse
      property: "value"
      to: 0.25
      duration: 700
      easing.type: Easing.InOutSine
    }
    NumberAnimation {
      target: ghostPulse
      property: "value"
      to: 0.7
      duration: 700
      easing.type: Easing.InOutSine
    }

    onValueChanged: sceneCanvas.ghostAlpha = value
  }

  Connections {
    target: ghostPulse
    function onRunningChanged() { game.paintScene() }
  }

  Connections {
    target: sceneCanvas
    function onGhostAlphaChanged() { game.paintScene() }
  }

  // Repaint whenever the world state changes. The loop calls step() every
  // 16ms; anything else (resizing, score, pause) goes through requestPaint.
  function paintScene() {
    sceneCanvas.requestPaint()
  }

  // The scoreboard plate and the two names stay 2D, drawn above the court.
  Rectangle {
    id: scoreboard

    x: (game.width - 340) / 2
    y: game.margin + 4
    width: 340
    height: 88
    radius: 10
    color: game.plateSurface
    border.color: Commons.Color.muted
    border.width: 2
  }

  Text {
    textFormat: Text.PlainText
    text: game.playerName
    color: game.plateLabelColor
    font.pixelSize: 14
    width: 120
    elide: Text.ElideRight
    horizontalAlignment: Text.AlignHCenter
    x: (game.width - 340) / 2 + 58 - width / 2
    y: game.margin + 66
    opacity: 0.85
  }

  Text {
    textFormat: Text.PlainText
    text: game.aiName
    color: game.plateLabelColor
    font.pixelSize: 14
    width: 120
    elide: Text.ElideRight
    horizontalAlignment: Text.AlignHCenter
    x: (game.width - 340) / 2 + 282 - width / 2
    y: game.margin + 66
    opacity: 0.85
  }

  Text {
    id: rallyMainScore
    textFormat: Text.PlainText
    text: String(game.rallyCount)
    color: game.labelColor(game.plateSurface, 5.5)
    font.pixelSize: 44
    font.bold: true
    horizontalAlignment: Text.AlignHCenter
    verticalAlignment: Text.AlignVCenter
    x: (game.width - 340) / 2 + 170 - 120 / 2
    y: game.margin + 8
    width: 120
    height: 58

    SequentialAnimation {
      id: rallyPop

      property real value: 1.0

      NumberAnimation {
        target: rallyPop
        property: "value"
        to: 1.14
        duration: 180
        easing.type: Easing.OutQuad
      }
      NumberAnimation {
        target: rallyPop
        property: "value"
        to: 1.0
        duration: 750
        easing.type: Easing.InOutQuad
      }
    }

    transform: Scale {
      xScale: rallyPop.value
      yScale: rallyPop.value
      origin.x: rallyMainScore.width / 2
      origin.y: rallyMainScore.height / 2
    }
  }

  Text {
    textFormat: Text.PlainText
    text: "rally"
      + (game.balls.length > 1 ? " · " + game.balls.length + " balls" : "")
    color: game.plateLabelColor
    font.pixelSize: 13
    horizontalAlignment: Text.AlignHCenter
    x: (game.width - 340) / 2 + 170 - width / 2
    y: game.margin + 64
  }

  // Player score cell (left side).
  Text {
    id: playerMainScore
    textFormat: Text.PlainText
    text: String(game.playerScore)
    color: Commons.Color.accent
    font.pixelSize: 44
    font.bold: true
    horizontalAlignment: Text.AlignHCenter
    verticalAlignment: Text.AlignVCenter
    x: (game.width - 340) / 2 + 58 - 60 / 2
    y: game.margin + 12
    width: 60
    height: 52

    SequentialAnimation {
      id: playerPop

      property real value: 1.0

      NumberAnimation {
        target: playerPop
        property: "value"
        to: 1.18
        duration: 200
        easing.type: Easing.OutQuad
      }
      NumberAnimation {
        target: playerPop
        property: "value"
        to: 1.0
        duration: 800
        easing.type: Easing.InOutQuad
      }
    }

    transform: Scale {
      xScale: playerPop.value
      yScale: playerPop.value
      origin.x: playerMainScore.width / 2
      origin.y: playerMainScore.height / 2
    }
  }

  // Machine score cell (right side).
  Text {
    id: aiMainScore
    textFormat: Text.PlainText
    text: String(game.aiScore)
    color: Commons.Color.urgent
    font.pixelSize: 44
    font.bold: true
    horizontalAlignment: Text.AlignHCenter
    verticalAlignment: Text.AlignVCenter
    x: (game.width - 340) / 2 + 282 - 60 / 2
    y: game.margin + 12
    width: 60
    height: 52

    SequentialAnimation {
      id: aiPop

      property real value: 1.0

      NumberAnimation {
        target: aiPop
        property: "value"
        to: 1.18
        duration: 200
        easing.type: Easing.OutQuad
      }
      NumberAnimation {
        target: aiPop
        property: "value"
        to: 1.0
        duration: 800
        easing.type: Easing.InOutQuad
      }
    }

    transform: Scale {
      xScale: aiPop.value
      yScale: aiPop.value
      origin.x: aiMainScore.width / 2
      origin.y: aiMainScore.height / 2
    }
  }

  // Status line, split across the bottom of the court — the controls on the
  // left, the always-live toggles on the right.
  Text {
    textFormat: Text.PlainText
    text: "a/d or ←/→ — paddle, space — serve/pause"
    color: game.labelColor(game.fieldSurface, 6.0)
    font.pixelSize: 12
    x: game.margin
    y: game.height - game.margin - 12
  }

  Text {
    textFormat: Text.PlainText
    text: "m — mute " + (game.muted ? "on" : "off") + ", esc — quit"
    color: game.labelColor(game.fieldSurface, 6.0)
    font.pixelSize: 12
    horizontalAlignment: Text.AlignRight
    x: game.width - game.margin - width
    y: game.height - game.margin - 12
  }

  // Paused card. Shown whenever the round is held.
  Rectangle {
    id: pauseOverlay

    anchors.fill: parent
    visible: pauseOverlay.opacity > 0
    opacity: game.paused && !game.gameOver && !game.abandonPrompt ? 1 : 0
    color: Commons.Util.alpha(Commons.Color.background, 0.62)

    Behavior on opacity {
      NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
    }

    Column {
      id: pauseColumn

      // Centered in the sky band above the court, so the card owns the view
      // while the floor stays readable.
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.top
      anchors.topMargin: game.margin + 100
      spacing: 12
      opacity: game.paused && !game.gameOver && !game.abandonPrompt ? 1 : 0
      scale: game.paused && !game.gameOver && !game.abandonPrompt ? 1 : 0.97

      Behavior on opacity {
        NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
      }
      Behavior on scale {
        NumberAnimation {
          duration: Style.duration(180)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }

      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: game.roundStarted ? "click to continue" : "click to begin"
        color: Commons.Color.foreground
        font.pixelSize: 26
        font.bold: true
      }

      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        visible: !game.waitingToServe
        text: game.roundStarted
          ? game.playerName + " " + game.playerScore + "  -  " + game.aiScore + " " + game.aiName
          : "first to " + game.winScore + " points wins the round"
        color: game.labelColor(game.fieldSurface, 5.5)
        font.pixelSize: 13
      }

      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        visible: game.waitingToServe
        text: game.server === "player" ? game.playerName + " to serve" : game.aiName + " to serve"
        color: game.fieldLabelColor
        font.pixelSize: 13
      }

      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: game.waitingToServe
          ? (game.server === "player"
            ? "a/d to position, spacebar to serve"
            : "the machine lines up and serves on its own")
          : "space or click resumes    a/d positions the paddle"
        color: game.labelColor(game.fieldSurface, 5.5)
        font.pixelSize: 12
      }
    }
  }

  // Game over card.
  Rectangle {
    id: overlay

    anchors.fill: parent
    visible: overlay.opacity > 0
    opacity: game.gameOver ? 1 : 0
    color: Commons.Util.alpha(Commons.Color.background, 0.84)

    Behavior on opacity {
      NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
    }

    Column {
      id: resultColumn

      anchors.centerIn: parent
      spacing: 18
      opacity: game.gameOver ? 1 : 0
      scale: game.gameOver ? 1 : 0.96

      Behavior on opacity {
        NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
      }
      Behavior on scale {
        NumberAnimation {
          duration: Style.duration(180)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }

      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: (game.playerScore > game.aiScore ? game.playerName : game.aiName) + " wins"
        color: Commons.Color.foreground
        font.pixelSize: 48
        font.bold: true
      }

      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: "press r/space/enter or click restart"
        color: game.labelColor(game.fieldSurface, 5.5)
        font.pixelSize: 14
      }

      Button {
        anchors.horizontalCenter: parent.horizontalCenter
        text: "Restart"
        bordered: true
        onClicked: game.restartGame()
      }
    }
  }

  // Abandon prompt. Escape mid-round asks before it destroys.
  Rectangle {
    id: abandonOverlay

    anchors.fill: parent
    visible: abandonOverlay.opacity > 0
    opacity: game.abandonPrompt ? 1 : 0
    color: Commons.Util.alpha(Commons.Color.background, 0.84)

    Behavior on opacity {
      NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
    }

    MouseArea {
      anchors.fill: parent
      acceptedButtons: Qt.LeftButton
    }

    Column {
      id: abandonColumn

      anchors.centerIn: parent
      spacing: 18
      opacity: game.abandonPrompt ? 1 : 0
      scale: game.abandonPrompt ? 1 : 0.96

      Behavior on opacity {
        NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
      }
      Behavior on scale {
        NumberAnimation {
          duration: Style.duration(180)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }

      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: "Abandon current game (Y/N)?"
        color: Commons.Color.foreground
        font.pixelSize: 34
        font.bold: true
      }

      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        textFormat: Text.PlainText
        text: "yes exits game, no continues this one"
        color: game.labelColor(game.fieldSurface, 5.5)
        font.pixelSize: 13
      }

      Row {
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: 14

        Button {
          text: "Yes"
          bordered: true
          onClicked: game.answerAbandon(true)
        }

        Button {
          text: "No"
          bordered: true
          onClicked: game.answerAbandon(false)
        }
      }
    }
  }

  // The input layer: focus holder and handler for every key.
  Item {
    id: inputLayer

    anchors.fill: parent
    focus: true

    onActiveFocusChanged: {
      if (activeFocus)
        return

      if (game.gameOver)
        game.clearHeldKeys()
      else
        game.pauseGame()
    }

    Keys.onPressed: function (event) {
      if (event.key === Qt.Key_M) {
        game.muted = !game.muted
        event.accepted = true
        return
      }

      if (game.abandonPrompt) {
        if (event.key === Qt.Key_Y)
          game.answerAbandon(true)
        else if (event.key === Qt.Key_N)
          game.answerAbandon(false)
        event.accepted = true
        return
      }

      if (game.gameOver
          && (event.key === Qt.Key_Space
            || event.key === Qt.Key_R
            || event.key === Qt.Key_Return
            || event.key === Qt.Key_Enter)) {
        game.restartGame()
        event.accepted = true
        return
      }

      if (game.waitingToServe && event.key === Qt.Key_Space) {
        if (game.server === "player")
          serveNow()
        event.accepted = true
        return
      }

      if (event.key === Qt.Key_Space) {
        game.togglePause()
        event.accepted = true
        return
      }

      if (game.paused
          && (event.key === Qt.Key_Return
            || event.key === Qt.Key_Enter)) {
        game.togglePause()
        event.accepted = true
        return
      }

      if (event.key === Qt.Key_Left || event.key === Qt.Key_A) {
        game.leftPressed = true
        event.accepted = true
      } else if (event.key === Qt.Key_Right || event.key === Qt.Key_D) {
        game.rightPressed = true
        event.accepted = true
      }
    }

    Keys.onReleased: function (event) {
      if (event.key === Qt.Key_Left || event.key === Qt.Key_A)
        game.leftPressed = false
      else if (event.key === Qt.Key_Right || event.key === Qt.Key_D)
        game.rightPressed = false
      else if (event.key === Qt.Key_Escape) {
        if (game.abandonPrompt)
          game.answerAbandon(false)
        else if (game.roundStarted && !game.gameOver)
          game.askAbandon()
        else if (game.gameOver) {
          game.restartGame()
          game.escapeRequested()
        } else
          game.escapeRequested()
        event.accepted = true
      }
    }
  }

  // The loop runs only while the window is on screen and the player has
  // released the round.
  Timer {
    id: gameTimer

    interval: 16
    running: game.active && !game.gameOver && (!game.paused || game.waitingToServe)
    repeat: true
    onTriggered: {
      game.step()
      game.paintScene()
    }
  }

  // Mute toggle and score changes repaint the scene too.
  onMutedChanged: game.paintScene()
  onPlayerScoreChanged: {
    if (playerScore !== 0)
      playerPop.restart()
    game.paintScene()
  }
  onAiScoreChanged: {
    if (aiScore !== 0)
      aiPop.restart()
    game.paintScene()
  }
  onRallyCountChanged: {
    if (rallyCount !== 0)
      rallyPop.restart()
    game.paintScene()
  }
  onAbandonPromptChanged: game.paintScene()
  onWaitingToServeChanged: game.paintScene()
  onPausedChanged: game.paintScene()
  onGameOverChanged: game.paintScene()
  onRoundStartedChanged: game.paintScene()
  onIntroClearedChanged: game.paintScene()
  onBallsChanged: game.paintScene()
  onPlayerCenterXChanged: game.paintScene()
  onAiCenterXChanged: game.paintScene()

  Component.onCompleted: {
    setOpeningPaddles()
    enterServeWait()
    game.paintScene()
  }

  // ----------------------------------------------------------------------
  // Game logic
  // ----------------------------------------------------------------------

  function playEffect(effect) {
    if (!game.muted)
      effect.play()
  }

  SoundEffect {
    id: pingSound
    source: "sounds/ping.wav"
  }

  SoundEffect {
    id: thudSound
    source: "sounds/thud.wav"
  }

  SoundEffect {
    id: whooshSound
    source: "sounds/whoosh.wav"
  }

  function serveSpeed() {
    return Math.min(maxBallSpeed, baseBallSpeed + totalScore * 0.45)
  }

  function hitSpeed() {
    return Math.min(maxBallSpeed, baseBallSpeed + totalScore * 0.45 + rallyCount * 0.22)
  }

  function playerSpeed() {
    return Math.min(14,
      basePlayerSpeed + totalScore * 0.22 + Math.max(0, scoreGap) * gapSpeedStep)
  }

  function aiSpeed() {
    var speed = baseAISpeed + totalScore * 0.35 + rallyCount * 0.09 - scoreGap * gapSpeedStep
    return clamp(speed, 3.5, 13)
  }

  // The machine never tracks the ball exactly: this offset is where that
  // error lives — it chases the tracked ball's lateral position plus this
  // number. Rolled at every serve and re-rolled at every stroke the player
  // makes.
  function rollAim() {
    var sloppiness = clamp(baseAimWobble + scoreGap * gapAimStep
      + rallyCount * rallyAimStep, minAimWobble, maxAimWobble)
    aiAimOffset = (Math.random() * 2 - 1) * sloppiness
  }

  function addBall(x, z, velX, velZ) {
    var b = {
      posX: x, posZ: z, velX: velX, velZ: velZ
    }
    game.balls = game.balls.concat([b])
    return b
  }

  function removeBall(b) {
    game.balls = game.balls.filter(function (other) { return other !== b })
  }

  function clearBalls() {
    game.balls = []
  }

  function registerHit() {
    rallyCount += 1
    game.playEffect(pingSound)

    if (rallyCount % ballSpawnHits === 0 && game.balls.length < maxBalls)
      spawnChaosBall()
  }

  function spawnChaosBall() {
    var speed = serveSpeed()
    var dir = Math.random() < 0.5 ? 1 : -1
    var angle = (Math.random() * 2 - 1) * (Math.PI / 3)
    var x = ballRadius + Math.random() * (courtWidth - 2 * ballRadius)

    addBall(x, worldDepth / 2, speed * Math.sin(angle), dir * speed * Math.cos(angle))
  }

  function serveBall() {
    if (gameOver)
      return

    clearBalls()
    rallyCount = 0

    var speed = serveSpeed()

    var dir
    var serveX
    var serveZ
    if (server === "player") {
      serveZ = paddleDepth
      serveX = playerCenterX
      dir = 1
    } else {
      serveZ = worldDepth - paddleDepth
      serveX = aiCenterX
      dir = -1
    }

    // Hot catch-up serve.
    var behind = (server === "player") ? scoreGap : -scoreGap
    if (behind >= gapServeAt)
      speed = Math.min(maxBallSpeed, speed + (behind - 1) * gapServeStep)

    rollAim()

    var angle = (Math.random() * 2 - 1) * (Math.PI / 5)

    addBall(serveX, serveZ, speed * Math.sin(angle), dir * speed * Math.cos(angle))
  }

  function step() {
    if (gameOver)
      return

    if (!waitingToServe)
      roundStarted = true

    // Player paddle movement — live even in serve standby.
    var pSpeed = playerSpeed()

    if (leftPressed)
      playerCenterX = clamp(playerCenterX - pSpeed, playerReach / 2, courtWidth - playerReach / 2)

    if (rightPressed)
      playerCenterX = clamp(playerCenterX + pSpeed, playerReach / 2, courtWidth - playerReach / 2)

    // AI paddle movement. During serve standby it walks to the mark it
    // picked for the serve, counts a beat settled there, then fires. In
    // play it chases the ball that reaches it first.
    if (waitingToServe) {
      if (server === "ai") {
        var markDelta = clamp(aiServeTarget - aiCenterX, -aiSpeed(), aiSpeed())
        aiCenterX = clamp(aiCenterX + markDelta, paddleHeight / 2, courtWidth - paddleHeight / 2)

        if (!game.abandonPrompt
            && Math.abs(aiServeTarget - aiCenterX) <= Math.max(2, aiSpeed())) {
          aiServeCount -= 1
          if (aiServeCount <= 0)
            serveNow()
        }
      }

      return
    }

    // In play: chase the incoming ball nearest the machine end.
    var chase = null
    for (var i = 0; i < game.balls.length; i += 1) {
      var incoming = game.balls[i]
      if (incoming.velZ > 0 && (chase === null || incoming.posZ > chase.posZ))
        chase = incoming
    }

    var target = chase !== null ? chase.posX + aiAimOffset : (courtWidth / 2)
    var aiDelta = clamp(target - aiCenterX, -aiSpeed(), aiSpeed())
    aiCenterX = clamp(aiCenterX + aiDelta, paddleHeight / 2, courtWidth - paddleHeight / 2)

    // Every ball in play moves and collides on the same frame. A snapshot is
    // walked because balls retired mid-frame / spawned mid-frame may change
    // the live list.
    var live = game.balls.slice()
    for (var j = 0; j < live.length && !gameOver; j += 1) {
      var ball = live[j]

      ball.posX += ball.velX
      ball.posZ += ball.velZ

      // Left/right wall bounce (the lateral dimension).
      if (ball.posX < ballRadius) {
        ball.posX = ballRadius
        if (ball.velX < 0) {
          ball.velX = -ball.velX
          game.playEffect(thudSound)
        }
      } else if (ball.posX > courtWidth - ballRadius) {
        ball.posX = courtWidth - ballRadius
        if (ball.velX > 0) {
          ball.velX = -ball.velX
          game.playEffect(thudSound)
        }
      }

      // Player paddle collision (the near end of the court).
      if (ball.velZ < 0
          && ball.posZ <= paddleDepth + ballRadius
          && ball.posZ >= -ballRadius
          && ball.posX + ballRadius >= playerCenterX - playerReach / 2
          && ball.posX - ballRadius <= playerCenterX + playerReach / 2) {

        ball.posZ = paddleDepth + ballRadius

        var playerOffset = (ball.posX - playerCenterX) / (playerReach / 2)
        playerOffset = clamp(playerOffset, -1, 1)

        if (Math.abs(playerOffset) < 0.05)
          playerOffset = (Math.random() < 0.5 ? -1 : 1) * 0.05

        var playerHitSpeed = hitSpeed()
        var playerAngle = playerOffset * (Math.PI / 4)

        ball.velZ = playerHitSpeed * Math.cos(playerAngle)
        ball.velX = playerHitSpeed * Math.sin(playerAngle)

        registerHit()
        rollAim()
      }

      // Machine paddle collision (the far end).
      if (ball.velZ > 0
          && ball.posZ + ballRadius >= worldDepth - paddleDepth
          && ball.posZ <= worldDepth + ballRadius
          && ball.posX + ballRadius >= aiCenterX - paddleHeight / 2
          && ball.posX - ballRadius <= aiCenterX + paddleHeight / 2) {

        ball.posZ = worldDepth - paddleDepth - ballRadius

        var aiOffset = (ball.posX - aiCenterX) / (paddleHeight / 2)
        aiOffset = clamp(aiOffset, -1, 1)

        if (Math.abs(aiOffset) < 0.05)
          aiOffset = (Math.random() < 0.5 ? -1 : 1) * 0.05

        var aiHitSpeed = hitSpeed() * machineHitScale
        var aiAngle = aiOffset * (Math.PI / 4)

        ball.velZ = -aiHitSpeed * Math.cos(aiAngle)
        ball.velX = aiHitSpeed * Math.sin(aiAngle)

        registerHit()
      }

      // A miss retires its ball and scores, but the rally itself carries
      // on as long as any ball is still alive somewhere on the field.
      if (ball.posZ <= 0) {
        aiScore += 1
        lastLoser = "player"
        game.playEffect(whooshSound)
        removeBall(ball)

        if (aiScore >= winScore)
          gameOver = true
      } else if (ball.posZ >= worldDepth) {
        playerScore += 1
        lastLoser = "ai"
        game.playEffect(whooshSound)
        removeBall(ball)

        if (playerScore >= winScore)
          gameOver = true
      }
    }

    if (!gameOver && game.balls.length === 0)
      scorePause()
  }

  property bool abandonWasPaused: false

  function askAbandon() {
    abandonWasPaused = paused
    pauseGame()
    abandonPrompt = true
  }

  function answerAbandon(leave) {
    abandonPrompt = false
    if (leave) {
      restartGame()
      escapeRequested()
    } else {
      paused = abandonWasPaused
      Qt.callLater(game.requestInputFocus)
    }
  }

  function restartGame() {
    playerScore = 0
    aiScore = 0
    rallyCount = 0
    gameOver = false
    lastLoser = ""
    clearHeldKeys()

    paused = false
    roundStarted = false
    introCleared = false

    setOpeningPaddles()

    enterServeWait()
    gameTimer.restart()

    Qt.callLater(game.requestInputFocus)
  }

  function resetGame() {
    gameOver = false
    restartGame()
  }
}
