function mountEpisodePlayer(model, header) {
  if (model.kind !== '播客') return
  const existing = header.querySelector('.episode-player')
  if (existing) return existing

  const player = document.createElement('div')
  player.className = 'episode-player is-compact'
  player.setAttribute('role', 'group')
  player.setAttribute('aria-label', '单集播放器')
  player.innerHTML = `
    <button class="episode-player-toggle" type="button" aria-label="播放" hidden>
      <svg viewBox="0 0 18 18" aria-hidden="true"><path fill="currentColor"/></svg>
    </button>
    <span class="episode-player-elapsed" aria-hidden="true" hidden></span>
    <div class="episode-player-track" hidden>
      <svg viewBox="0 0 480 36" preserveAspectRatio="none" aria-hidden="true"></svg>
      <input type="range" min="0" step="any" aria-label="收听位置" disabled>
    </div>
    <span class="episode-player-duration" aria-hidden="true" hidden></span>
    <button class="episode-player-rate" type="button" hidden></button>
    <span class="episode-player-status" role="status">正在检查音轨…</span>`

  const jump = document.createElement('button')
  jump.className = 'episode-player-jump'
  jump.hidden = true
  jump.onclick = () => command('seek', player.cueStart)
  player.append(jump)
  const button = player.querySelector('.episode-player-toggle')
  const rateButton = player.querySelector('.episode-player-rate')
  const icon = button.querySelector('path')
  const elapsed = player.querySelector('.episode-player-elapsed')
  const track = player.querySelector('.episode-player-track')
  const slider = track.querySelector('input')
  const duration = player.querySelector('.episode-player-duration')
  const status = player.querySelector('.episode-player-status')
  const wave = track.querySelector('svg')
  const svgNS = 'http://www.w3.org/2000/svg'

  // The bars are decorative. The colored portion follows the native playback clock.
  for (let index = 0; index < 106; index++) {
    const bar = document.createElementNS(svgNS, 'rect')
    const height = Math.round(4 + 25 * Math.abs(Math.sin(index * 78.89) * Math.cos(index * .2)))
    bar.setAttribute('x', String(index * 4.53))
    bar.setAttribute('y', String((36 - height) / 2))
    bar.setAttribute('width', '2.55')
    bar.setAttribute('height', String(height))
    bar.setAttribute('rx', '1.27')
    wave.append(bar)
  }
  const progress = wave.cloneNode(true)
  progress.classList.add('episode-player-progress')
  track.insertBefore(progress, slider)
  header.append(player)

  const finiteSeconds = value => Number.isFinite(value) && value > 0 ? value : 0
  const stamp = value => {
    const seconds = Math.floor(value)
    return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}`
  }

  let current = null
  let preview = null
  let error = ''
  let commandPending = false
  let revision = 0
  let timer
  let playbackID = null
  player.dispose = () => {
    clearTimeout(timer)
    if (playbackID) void request('pause').catch(() => {})
    player.remove()
  }

  function render() {
    const available = current?.available === true
    const playing = available && current.playing === true
    const total = available ? finiteSeconds(current.duration) : 0
    const actual = available ? finiteSeconds(current.position) : 0
    const position = total > 0 ? Math.min(preview ?? actual, total) : actual
    const canSeek = available && total > 0
    const label = playing ? '暂停' : '播放'

    player.classList.toggle('is-compact', !available)
    jump.hidden = !canSeek || !Number.isFinite(player.cueStart) || player.cueStart >= total
    if (!jump.hidden) jump.textContent = '定位到 ' + stamp(player.cueStart)
    button.hidden = rateButton.hidden = !available
    button.setAttribute('aria-label', label)
    button.title = label
    icon.setAttribute('d', playing ? 'M4 3h3v12H4zm7 0h3v12h-3z' : 'M6 3l10 6-10 6z')
    const rate = `${current?.rate ?? 1}×`
    rateButton.textContent = rate
    rateButton.setAttribute('aria-label', `播放倍率 ${rate}，点击切换`)
    rateButton.title = '切换播放倍率'
    elapsed.hidden = track.hidden = duration.hidden = !available
    slider.disabled = !canSeek
    slider.max = String(total || 1)
    slider.value = String(canSeek ? position : 0)
    slider.setAttribute('aria-valuetext', canSeek ? `${stamp(position)} / ${stamp(total)}` : '时长未知')
    track.style.setProperty('--episode-progress', `${canSeek ? position / total * 100 : 0}%`)
    elapsed.textContent = available ? stamp(position) : ''
    duration.textContent = available ? (total > 0 ? stamp(total) : '—:—') : ''
    const message = error || (available ? '' : '没有本地音轨')
    status.hidden = !message
    if (status.textContent !== message) status.textContent = message
  }

  async function request(action, seconds) {
    const handler = window.webkit?.messageHandlers?.spark
    if (!handler) throw new Error('播放器桥接不可用')
    const payload = { type: 'episodePlayer', action }
    if (action === 'seek') payload.seconds = seconds
    if (action === 'pause') payload.playbackID = playbackID
    const state = await handler.postMessage(payload)
    if (typeof state?.available !== 'boolean') throw new Error('播放状态不可用')
    return state
  }

  function schedule() {
    clearTimeout(timer)
    if (player.isConnected && current?.available) timer = setTimeout(poll, 500)
  }

  async function poll() {
    if (!player.isConnected) return
    const version = revision
    try {
      const state = await request('state')
      if (version !== revision || !player.isConnected) return
      current = state
      if (!state.available) preview = null
    } catch {
      if (version !== revision || !player.isConnected) return
      current = null
      preview = null
      error = '无法获取播放状态'
    }
    render()
    schedule()
  }

  async function command(action, seconds) {
    if (commandPending || !current?.available) return
    commandPending = true
    revision++
    clearTimeout(timer)
    error = ''
    try {
      current = await request(action, seconds)
      if (action === 'toggle') {
        playbackID = current.playing ? current.playbackID : null
        if (!player.isConnected && playbackID) player.dispose()
      }
    } catch {
      error = {
        seek: '无法跳转到此位置',
        toggle: '无法切换播放状态',
        cycleRate: '无法切换播放倍率'
      }[action]
    } finally {
      preview = null
      commandPending = false
      if (player.isConnected) {
        render()
        schedule()
      }
    }
  }

  button.addEventListener('click', () => command('toggle'))
  rateButton.addEventListener('click', () => command('cycleRate'))
  slider.addEventListener('input', () => {
    preview = slider.valueAsNumber
    render()
  })
  slider.addEventListener('change', () => {
    if (!commandPending) command('seek', slider.valueAsNumber)
  })
  const cancelPreview = () => {
    if (commandPending || preview === null) return
    preview = null
    render()
  }
  slider.addEventListener('pointercancel', cancelPreview)
  slider.addEventListener('blur', cancelPreview)
  player.refresh = () => { render(); if (!commandPending) void poll() }
  return player
}
