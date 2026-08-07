import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'

if (!String.prototype.format) {
	Object.defineProperty(String.prototype, 'format', {
		value: function(...values) {
			let index = 0
			return String(this).replace(/%(%|s|d)/g, (match, kind) => {
				if (kind === '%') return '%'
				const value = values[index++]
				return kind === 'd' ? String(Number(value)) : String(value)
			})
		}
	})
}

function element(tag, attributes, children) {
	if (Array.isArray(tag))
		return { tag: 'fragment', attributes: {}, children: tag }
	if (attributes == null || Array.isArray(attributes) || typeof attributes !== 'object' || attributes.tag) {
		children = attributes
		attributes = {}
	}
	const node = {
		tag,
		attributes,
		children: [],
		replaceChildren(...replacements) {
			this.children = replacements
			for (const child of this.children) {
				if (child && typeof child === 'object')
					child.parentNode = this
			}
		}
	}
	node.replaceChildren(...(Array.isArray(children) ? children : children == null ? [] : [ children ]))
	return node
}

function descendants(node, tag) {
	if (node == null || typeof node !== 'object') return []
	const own = node.tag === tag ? [ node ] : []
	return own.concat((node.children || []).flatMap((child) => descendants(child, tag)))
}

function textContent(node) {
	if (node == null || node === false) return ''
	if (typeof node === 'string' || typeof node === 'number') return String(node)
	if (Array.isArray(node)) return node.map(textContent).join(' ')
	return textContent(node.children)
}

function textContentExcluding(node, excludedTag) {
	if (node == null || node === false) return ''
	if (typeof node === 'string' || typeof node === 'number') return String(node)
	if (Array.isArray(node)) return node.map((item) => textContentExcluding(item, excludedTag)).join(' ')
	if (node.tag === excludedTag) return ''
	return textContentExcluding(node.children, excludedTag)
}

async function loadView(name, apiOverrides = {}, environment = {}) {
	const source = await readFile(
		new URL(`../luci-app-easytier-pro/htdocs/luci-static/resources/view/easytier-pro/${name}.js`, import.meta.url),
		'utf8'
	)
	const api = {
		requireOk(result) {
			if (result?.ok === false) throw new Error(result.error || 'request failed')
			return result
		},
		...apiOverrides
	}
	const ui = {
		createHandlerFn(context, method, ...args) {
			return () => context[method](...args)
		},
		addNotification() {},
		hideModal() {},
		showModal() {},
		...(environment.ui || {})
	}
	const L = {
		bind(method, context, ...args) { return method.bind(context, ...args) },
		resolveDefault(promise, fallback) { return Promise.resolve(promise).catch(() => fallback) },
		resource(path) { return `/luci-static/resources/${path}` },
		url(...segments) { return `/cgi-bin/luci/${segments.join('/')}` }
	}
	class FormSection {
		constructor(...args) {
			this.args = args
			this.tabs = []
			this.options = []
		}
		tab(id, title, description) {
			this.tabs.push({ id, title, description })
		}
		option(type, name, title, description) {
			const option = { type, name, title, description }
			this.options.push(option)
			return option
		}
		taboption(tab, type, name, title, description) {
			const option = this.option(type, name, title, description)
			option.tab = tab
			return option
		}
	}
	class FormMap {
		constructor(config, title, description) {
			this.config = config
			this.title = title
			this.description = description
			this.sections = []
		}
		section(type, ...args) {
			const section = new FormSection(...args)
			section.type = type
			this.sections.push(section)
			return section
		}
		render() { return this }
	}
	const form = {
		Map: FormMap,
		NamedSection: 'NamedSection',
		Flag: 'Flag',
		Value: 'Value'
	}
	const factory = new Function(
		'view', 'ui', 'api', 'L', 'E', '_', 'window', 'document', 'cbi_update_table', 'form', 'etui',
		source
	)
	const browserWindow = {
		location: {},
		open() {},
		setTimeout() {},
		clearTimeout() {},
		...(environment.window || {})
	}
	return factory(
		{ extend: (definition) => definition },
		ui,
		api,
		L,
		element,
		(value) => value,
		browserWindow,
		{},
		() => {},
		form,
		{ ensureStyles() {} }
	)
}

async function loadUiHelper(document) {
	const source = await readFile(
		new URL('../luci-app-easytier-pro/htdocs/luci-static/resources/easytier-pro/ui.js', import.meta.url),
		'utf8'
	)
	const factory = new Function('baseclass', 'L', 'document', source)
	return factory(
		{ extend: (definition) => definition },
		{ resource: (path) => `/luci-static/resources/${path}` },
		document
	)
}

const overview = await loadView('overview')
const unavailable = overview.render([
	{ ok: false, error: 'state_unavailable' },
	{ ok: false, error: 'state_unavailable' },
	{ ok: false, state: 'idle', percent: 0 },
	{ ok: false, error: 'state_unavailable' },
	{ ok: false, error: 'state_unavailable' }
])
const unavailableText = textContent(unavailable)

assert.match(unavailableText, /EasyTier Pro is unavailable/)
assert.match(unavailableText, /Try again/)

const firstUse = overview.render([
	{ ok: true, running: false, token_present: false, core_installed: false },
	{ ok: true, logged_in: false },
	{ ok: true, state: 'idle', percent: 0 },
	{ ok: false, error: 'service_not_running' },
	{ ok: false, error: 'no_workspace' }
])
const firstUseText = textContent(firstUse)
const firstUseButtons = descendants(firstUse, 'button')
const firstUsePrimaryButtons = firstUseButtons
	.filter((button) => String(button.attributes.class || '').includes('etp-primary-action'))
	.map((button) => textContent(button).trim())

assert.match(firstUseText, /Connect this router to your EasyTier network/)
assert.deepEqual(firstUsePrimaryButtons, [ 'Get started' ])
assert.doesNotMatch(firstUseText, /Machine ID|Core version|Configuration server/)

const signedIn = overview.render([
	{ ok: true, running: false, token_present: false, core_installed: false },
	{ ok: true, logged_in: true },
	{ ok: true, state: 'idle', percent: 0 },
	{ ok: false, error: 'service_not_running' },
	{ ok: false, error: 'no_workspace' }
])
const signedInText = textContent(signedIn)
const signedInPrimaryButtons = descendants(signedIn, 'button')
	.filter((button) => String(button.attributes.class || '').includes('etp-primary-action'))
	.map((button) => textContent(button).trim())

assert.match(signedInText, /Finish setting up this router/)
assert.deepEqual(signedInPrimaryButtons, [ 'Continue setup' ])
assert.doesNotMatch(signedInText, /Machine ID|Core version|Configuration server/)

const runtimeMissing = overview.render([
	{ ok: true, running: false, token_present: true, core_installed: false },
	{ ok: true, logged_in: true, workspace_id: 'workspace-1' },
	{ ok: true, state: 'idle', percent: 0 },
	{ ok: false, error: 'service_not_running' },
	{ ok: false, error: 'router_not_enrolled' }
])
const runtimeMissingText = textContent(runtimeMissing)
const runtimePrimaryButtons = descendants(runtimeMissing, 'button')
	.filter((button) => String(button.attributes.class || '').includes('etp-primary-action'))
	.map((button) => textContent(button).trim())

assert.match(runtimeMissingText, /Install EasyTier on this router/)
assert.deepEqual(runtimePrimaryButtons, [ 'Install and continue' ])
assert.doesNotMatch(runtimeMissingText, /Machine ID|Core version|Configuration server/)

const serviceStopped = overview.render([
	{ ok: true, running: false, token_present: true, core_installed: true },
	{ ok: true, logged_in: true, workspace_id: 'workspace-1' },
	{ ok: true, state: 'completed', percent: 100 },
	{ ok: false, error: 'service_not_running' },
	{ ok: false, error: 'router_not_enrolled' }
])
const serviceStoppedText = textContent(serviceStopped)
const servicePrimaryButtons = descendants(serviceStopped, 'button')
	.filter((button) => String(button.attributes.class || '').includes('etp-primary-action'))
	.map((button) => textContent(button).trim())

assert.match(serviceStoppedText, /Ready to connect/)
assert.deepEqual(servicePrimaryButtons, [ 'Start connection' ])

const networkReady = overview.renderRunningState(
	{ ok: true, running: true, token_present: true, core_installed: true },
	{ ok: true, logged_in: true, workspace_id: 'workspace-1' },
	{ ok: true, state: 'completed', percent: 100 },
	{ ok: true, interfaces: [ 'tun0' ], peers: [] },
	{
		ok: true,
		enrolled: true,
		machine: { networks: [] },
		networks: [ { id: 'network-1', name: 'Home network', ipv4_cidr: '10.20.0.0/16' } ]
	}
)
const networkReadyText = textContent(networkReady)
const networkPrimaryButtons = descendants(networkReady, 'button')
	.filter((button) => String(button.attributes.class || '').includes('etp-primary-action'))
	.map((button) => textContent(button).trim())

assert.match(networkReadyText, /Choose a network/)
assert.deepEqual(networkPrimaryButtons, [ 'Connect to Home network' ])

const connected = overview.renderRunningState(
	{
		ok: true,
		running: true,
		token_present: true,
		core_installed: true,
		core_version: 'easytier-core 2.6.4',
		machine_id: '30426425-ae3f-4a05-ab01-2e609029f8a7'
	},
	{ ok: true, logged_in: true, workspace_id: 'workspace-1' },
	{ ok: true, state: 'completed', percent: 100, version: 'v2.6.4' },
	{ ok: true, interfaces: [ 'tun0' ], peers: [ {}, {} ], stats: [] },
	{
		ok: true,
		enrolled: true,
		machine: {
			networks: [ { id: 'network-1', name: 'Home network', node_ipv4: '10.20.0.4' } ]
		},
		networks: [ { id: 'network-1', name: 'Home network', ipv4_cidr: '10.20.0.0/16' } ]
	}
)
const connectedText = textContent(connected)
const connectedPrimaryText = textContentExcluding(connected, 'details')
const connectedDetails = descendants(connected, 'details')

assert.match(connectedText, /Connected/)
assert.match(connectedPrimaryText, /Home network/)
assert.match(connectedPrimaryText, /10\.20\.0\.4/)
assert.match(connectedPrimaryText, /2 devices reachable/)
assert.doesNotMatch(connectedPrimaryText, /Machine ID|Core version|Tunnel interface/)
assert.equal(connectedDetails.length, 1)
assert.match(textContent(connectedDetails[0]), /Machine ID|Core version|Tunnel interface/)

const connectedDuringConsoleOutage = overview.renderRunningState(
	{
		ok: true,
		running: true,
		token_present: true,
		core_installed: true,
		core_version: 'easytier-core 2.6.4'
	},
	{ ok: true, logged_in: true, workspace_id: 'workspace-1' },
	{ ok: true, state: 'completed', percent: 100 },
	{ ok: true, interfaces: [ 'tun0' ], peers: [] },
	{ ok: false, error: 'console_unreachable' }
)
const connectedDuringConsoleOutageText = textContent(connectedDuringConsoleOutage)

assert.match(connectedDuringConsoleOutageText, /Connection details unavailable/)
assert.match(connectedDuringConsoleOutageText, /tunnel is active/i)
assert.doesNotMatch(connectedDuringConsoleOutageText, /\bConnected\b|Connection is working/)
assert.doesNotMatch(connectedDuringConsoleOutageText, /Finishing router registration/)

const runningWithoutTunnel = overview.renderRunningState(
	{ ok: true, running: true, token_present: true, core_installed: true },
	{ ok: true, logged_in: true, workspace_id: 'workspace-1' },
	{ ok: true, state: 'completed', percent: 100 },
	{ ok: true, interfaces: [], peers: [] },
	{
		ok: true,
		enrolled: true,
		machine: { networks: [ { id: 'network-1', name: 'Home network' } ] },
		networks: [ { id: 'network-1', name: 'Home network' } ]
	}
)
const runningWithoutTunnelText = textContent(runningWithoutTunnel)

assert.match(runningWithoutTunnelText, /Connection needs attention/)
assert.match(runningWithoutTunnelText, /no active EasyTier tunnel/i)
assert.doesNotMatch(runningWithoutTunnelText, /\bConnected\b|Connection is working/)

let statusNetworkListCalls = 0
const localStatusOverview = await loadView('overview', {
	status: async () => ({ ok: true }),
	authStatus: async () => ({ ok: true }),
	downloadStatus: async () => ({ ok: true, state: 'idle' }),
	localSummary: async () => ({ ok: false, error: 'service_not_running' }),
	networkList: async () => {
		statusNetworkListCalls += 1
		return { ok: false, error: 'console_unreachable' }
	}
})
const localStatusData = await localStatusOverview.load()

assert.equal(localStatusData.length, 4)
assert.equal(statusNetworkListCalls, 0)

let resolveDeferredNetworks
const deferredOverview = await loadView('overview', {
	networkList: () => new Promise((resolve) => { resolveDeferredNetworks = resolve })
})
const deferredPage = deferredOverview.render([
	{ ok: true, running: true, token_present: true, core_installed: true },
	{ ok: true, logged_in: true, workspace_id: 'workspace-1' },
	{ ok: true, state: 'completed', percent: 100 },
	{ ok: true, interfaces: [ 'tun0' ], peers: [] }
])

assert.match(textContent(deferredPage), /Checking connection/)
await Promise.resolve()
resolveDeferredNetworks({
	ok: true,
	enrolled: true,
	machine: { networks: [] },
	networks: [ { id: 'network-1', name: 'Home network' } ]
})
await new Promise((resolve) => setImmediate(resolve))
assert.match(textContent(deferredPage), /Choose a network/)

let resumedInstallTimer = null
const resumedInstallOverview = await loadView('overview', {
	downloadStatus: async () => ({ ok: true, state: 'running', percent: 42 })
}, {
	window: {
		setTimeout(callback) {
			resumedInstallTimer = callback
			return 19
		}
	}
})
const resumedInstallPage = resumedInstallOverview.render([
	{ ok: true, running: false, token_present: true, core_installed: false },
	{ ok: true, logged_in: true, workspace_id: 'workspace-1' },
	{ ok: true, state: 'running', phase: 'download', percent: 42 },
	{ ok: false, error: 'service_not_running' }
])

assert.match(textContent(resumedInstallPage), /Preparing EasyTier/)
assert.equal(typeof resumedInstallTimer, 'function')

let backgroundModalBody = []
let hiddenInstallModals = 0
let backgroundReloads = 0
const backgroundInstallOverview = await loadView('overview', {}, {
	window: {
		location: { reload() { backgroundReloads += 1 } }
	},
	ui: {
		showModal(title, body) { backgroundModalBody = body },
		hideModal() { hiddenInstallModals += 1 }
	}
})
backgroundInstallOverview.showGuidedInstallProgress({ state: 'running', phase: 'download', percent: 42 })
const continueInBackground = backgroundModalBody.flatMap((item) => descendants(item, 'button'))
	.find((button) => textContent(button).trim() === 'Continue in background')

continueInBackground.attributes.click()
assert.equal(backgroundInstallOverview.setupInBackground, true)
assert.equal(hiddenInstallModals, 1)
assert.equal(backgroundReloads, 0)

const guidedCalls = []
const guidedOverview = await loadView('overview', {
	workspaceActivate: async (workspaceId) => {
		guidedCalls.push(`workspace:${workspaceId}`)
		return { ok: true, needs_download: true }
	},
	downloadStart: async () => {
		guidedCalls.push('download:start')
		return { ok: true }
	},
	downloadStatus: async () => ({ ok: true, state: 'running', percent: 1 })
})

await guidedOverview.activateWorkspace({ id: 'workspace-1', name: 'Home' })
assert.deepEqual(guidedCalls.slice(0, 2), [ 'workspace:workspace-1', 'download:start' ])

let busyInstallTimer
const busyInstallOverview = await loadView('overview', {
	downloadStart: async () => ({ ok: false, error: 'download_busy' })
}, {
	window: {
		setTimeout(callback) {
			busyInstallTimer = callback
			return 17
		}
	}
})

await busyInstallOverview.startGuidedInstall()
assert.equal(typeof busyInstallTimer, 'function')

let failedPollTimer
const failedPollModals = []
const failedPollOverview = await loadView('overview', {
	downloadStart: async () => ({ ok: true }),
	downloadStatus: async () => ({ ok: false, error: 'console_unreachable' })
}, {
	window: {
		setTimeout(callback) {
			failedPollTimer = callback
			return 18
		}
	},
	ui: {
		showModal(title) { failedPollModals.push(title) }
	}
})

await failedPollOverview.startGuidedInstall()
await failedPollTimer()
assert.equal(failedPollModals.at(-1), 'Unable to check installation progress')

const automaticNetworkCalls = []
const automaticNetworkOverview = await loadView('overview', {
	workspaceActivate: async (workspaceId) => {
		automaticNetworkCalls.push(`workspace:${workspaceId}`)
		return { ok: true, needs_download: false }
	},
	networkList: async () => {
		automaticNetworkCalls.push('network:list')
		return {
			ok: true,
			enrolled: true,
			machine: { networks: [] },
			networks: [ { id: 'network-1', name: 'Home network' } ]
		}
	},
	networkJoin: async (networkId) => {
		automaticNetworkCalls.push(`network:${networkId}`)
		return { ok: true }
	}
})

await automaticNetworkOverview.activateWorkspace({ id: 'workspace-1', name: 'Home' })
assert.deepEqual(automaticNetworkCalls, [
	'workspace:workspace-1',
	'network:list',
	'network:network-1'
])

const networksView = await loadView('networks')
const networksPage = networksView.render({
	ok: true,
	enrolled: true,
	machine_id: '30426425-ae3f-4a05-ab01-2e609029f8a7',
	machine: {
		networks: [ { id: 'network-1', name: 'Home network', node_ipv4: '10.20.0.4' } ]
	},
	networks: [
		{ id: 'network-1', name: 'Home network', ipv4_cidr: '10.20.0.0/16' },
		{ id: 'network-2', name: 'Studio network', ipv4_cidr: '10.30.0.0/16' }
	]
})
const networksPageText = textContent(networksPage)

assert.match(networksPageText, /Your networks/)
assert.match(networksPageText, /Connected to Home network/)
assert.match(networksPageText, /10\.20\.0\.4/)
assert.match(networksPageText, /Connect to Studio network/)
assert.doesNotMatch(networksPageText, /Machine ID/)
assert.equal(descendants(networksPage, 'table').length, 0)

const settingsView = await loadView('settings')
const settingsMap = settingsView.render()
const settingsSection = settingsMap.sections[0]
const everydayOptions = settingsSection.options
	.filter((option) => option.tab === 'everyday')
	.map((option) => option.title)
const advancedOptions = settingsSection.options
	.filter((option) => option.tab === 'advanced')
	.map((option) => option.title)

assert.deepEqual(settingsSection.tabs.map((tab) => tab.title), [ 'Everyday settings', 'Advanced' ])
assert.deepEqual(everydayOptions, [
	'Connect automatically after reboot',
	'Let EasyTier devices access this router',
	'Let EasyTier devices access the LAN',
	'Let LAN devices access EasyTier'
])
assert.ok(advancedOptions.includes('Console API URL'))
assert.ok(advancedOptions.includes('Runtime install directory'))
assert.ok(advancedOptions.includes('LAN firewall zone'))

const diagnosticsView = await loadView('logs')
const diagnosticsPage = diagnosticsView.render([
	{ ok: true, running: true, token_present: true },
	{ ok: true, interfaces: [ 'tun0' ] },
	{ ok: true, logs: 'easytier-pro: service ready' }
])
const diagnosticsText = textContent(diagnosticsPage)

assert.match(diagnosticsText, /Diagnostics/)
assert.match(diagnosticsText, /Connection looks healthy/)
assert.match(diagnosticsText, /tun0/)
assert.match(diagnosticsText, /Recent activity/)

const appendedStyles = []
const styleDocument = {
	head: { appendChild: (node) => appendedStyles.push(node) },
	getElementById(id) { return appendedStyles.find((node) => node.id === id) || null },
	createElement(tag) {
		return { tag }
	}
}
const uiHelper = await loadUiHelper(styleDocument)
uiHelper.ensureStyles()
uiHelper.ensureStyles()

assert.equal(appendedStyles.length, 1)
assert.equal(appendedStyles[0].rel, 'stylesheet')
assert.equal(appendedStyles[0].href, '/luci-static/resources/easytier-pro/app.css')

console.log('ui behavior tests passed')
