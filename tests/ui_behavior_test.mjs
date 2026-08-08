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
	const scalarTextChild = !Array.isArray(children) &&
		(typeof children === 'string' || typeof children === 'number')
	const node = {
		tag,
		attributes,
		scalarTextChild,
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
	if (Array.isArray(node)) return node.flatMap((child) => descendants(child, tag))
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

function unsafeScalarTextElements(node, payload) {
	if (node == null || typeof node !== 'object') return []
	const own = node.scalarTextChild && textContent(node).includes(payload) ? [ node ] : []
	return own.concat((node.children || []).flatMap((child) => unsafeScalarTextElements(child, payload)))
}

function hasClass(node, className) {
	return String(node?.attributes?.class || '').split(/\s+/).includes(className)
}

function assertNativeTables(node, label) {
	for (const table of descendants(node, 'table')) {
		for (const row of descendants(table, 'tr'))
			assert.ok(hasClass(row, 'tr'), `${label} has a table row without LuCI's tr class`)
		for (const heading of descendants(table, 'th'))
			assert.ok(hasClass(heading, 'th'), `${label} has a table heading without LuCI's th class`)
		for (const cell of descendants(table, 'td'))
			assert.ok(hasClass(cell, 'td'), `${label} has a table cell without LuCI's td class`)
	}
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
		connectionChangeStatus: async () => ({ ok: true, state: 'idle' }),
		...apiOverrides
	}
	const ui = {
		createHandlerFn(context, method, ...args) {
			return (...runtimeArgs) => context[method](...args, ...runtimeArgs)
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
		'view', 'ui', 'api', 'L', 'E', '_', 'window', 'document', 'cbi_update_table', 'form',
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
		form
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
	.filter((button) => String(button.attributes.class || '').includes('cbi-button-positive'))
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
	.filter((button) => String(button.attributes.class || '').includes('cbi-button-positive'))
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
	.filter((button) => String(button.attributes.class || '').includes('cbi-button-positive'))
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
	.filter((button) => String(button.attributes.class || '').includes('cbi-button-positive'))
	.map((button) => textContent(button).trim())

assert.match(serviceStoppedText, /Ready to connect/)
assert.deepEqual(servicePrimaryButtons, [ 'Start connection' ])

for (const [ label, page ] of [
	[ 'unavailable overview', unavailable ],
	[ 'first-use overview', firstUse ],
	[ 'signed-in overview', signedIn ],
	[ 'runtime setup overview', runtimeMissing ],
	[ 'stopped-service overview', serviceStopped ]
]) {
	assert.equal(descendants(page, 'header').length, 0,
		`${label} must not collide with the LuCI theme header`)
}
for (const step of descendants(firstUse, 'li'))
	assert.equal(descendants(step, 'br').length, 1, 'first-use steps must separate titles from descriptions')

const networkReady = overview.renderRunningState(
	{ ok: true, running: true, token_present: true, core_installed: true },
	{ ok: true, logged_in: true, workspace_id: 'workspace-1' },
	{ ok: true, state: 'completed', percent: 100 },
	{ ok: true, interfaces: [ 'tun0' ], peers: [] },
	{
		ok: true,
		enrolled: true,
		machine: { networks: [] },
		networks: [
			{ id: 'network-1', name: 'Home network', ipv4_cidr: '10.20.0.0/16' },
			{ id: 'network-2', name: 'Studio network', ipv4_cidr: '10.30.0.0/16' }
		]
	}
)
const networkReadyText = textContent(networkReady)
const networkJoinButtons = descendants(networkReady, 'button')
	.map((button) => textContent(button).trim())

assert.equal(descendants(networkReady, 'table')
	.filter((table) => table.attributes.id === 'easytier-pro-network-table').length, 1)
assert.match(networkReadyText, /Home network/)
assert.match(networkReadyText, /Studio network/)
assert.match(networkReadyText, /Not joined/)
const networkReadyStatus = descendants(networkReady, 'div')
	.find((item) => String(item.attributes.class || '').includes('alert-message') &&
		textContent(item).includes('No networks joined'))
assert.match(String(networkReadyStatus.attributes.class), /\bnotice\b/)
assert.doesNotMatch(String(networkReadyStatus.attributes.class), /\bsuccess\b/)
assert.ok(networkJoinButtons.includes('Join Home network'))
assert.ok(networkJoinButtons.includes('Join Studio network'))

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
assert.match(connectedText, /1 network joined; 2 devices reachable/)
assert.match(connectedPrimaryText, /Home network/)
assert.match(connectedPrimaryText, /10\.20\.0\.4/)
assert.match(connectedPrimaryText, /2 devices reachable/)
assert.doesNotMatch(connectedPrimaryText, /Machine ID|Core version|Tunnel interface/)
assert.equal(connectedDetails.length, 1)
assert.match(textContent(connectedDetails[0]), /Machine ID|Core version|Tunnel interface/)
assertNativeTables(connected, 'connected overview')

const multiNetworkOverview = overview.renderRunningState(
	{
		ok: true,
		running: true,
		token_present: true,
		core_installed: true,
		core_version: 'easytier-core 2.6.4',
		machine_id: '30426425-ae3f-4a05-ab01-2e609029f8a7'
	},
	{ ok: true, logged_in: true, workspace_id: 'workspace-1' },
	{ ok: true, state: 'completed', percent: 100 },
	{ ok: true, interfaces: [ 'tun0' ], peers: [] },
	{
		ok: true,
		enrolled: true,
		machine: {
			networks: [ { id: 'network-1', name: 'Home network', node_ipv4: '10.20.0.4' } ]
		},
		networks: [
			{ id: 'network-1', name: 'Home network', ipv4_cidr: '10.20.0.0/16' },
			{ id: 'network-2', name: 'Studio network', ipv4_cidr: '10.30.0.0/16' }
		]
	}
)
const multiNetworkOverviewText = textContent(multiNetworkOverview)
const multiNetworkOverviewButtons = descendants(multiNetworkOverview, 'button')
	.map((button) => textContent(button).trim())

assert.equal(descendants(multiNetworkOverview, 'table')
	.filter((table) => table.attributes.id === 'easytier-pro-network-table').length, 1)
assert.match(multiNetworkOverviewText, /Home network/)
assert.match(multiNetworkOverviewText, /Studio network/)
assert.match(multiNetworkOverviewText, /10\.20\.0\.4/)
assert.match(multiNetworkOverviewText, /10\.30\.0\.0\/16/)
assert.ok(multiNetworkOverviewButtons.includes('Leave Home network'))
assert.ok(multiNetworkOverviewButtons.includes('Join Studio network'))
assert.doesNotMatch(multiNetworkOverviewText, /Change network/)

const htmlPayload = '<img src=x onerror=alert(1)>'
const maliciousNetwork = { id: 'network-xss', name: htmlPayload, ipv4_cidr: '10.40.0.0/16' }
let maliciousNetworkModalTitle = null
const maliciousNetworkOverview = await loadView('overview', {
	networkJoin: async () => ({ ok: false, error: 'expected-test-error' })
}, {
	ui: {
		showModal(title) { maliciousNetworkModalTitle = title }
	}
})
const maliciousNetworkPage = maliciousNetworkOverview.renderRunningState(
	{ ok: true, running: true, token_present: true, core_installed: true },
	{ ok: true, logged_in: true, workspace_id: 'workspace-1' },
	{ ok: true, state: 'completed', percent: 100 },
	{ ok: true, interfaces: [ 'tun0' ], peers: [] },
	{
		ok: true,
		enrolled: true,
		machine: { networks: [] },
		networks: [ maliciousNetwork ]
	}
)
assert.match(textContent(maliciousNetworkPage), /<img src=x onerror=alert\(1\)>/)
assert.deepEqual(unsafeScalarTextElements(maliciousNetworkPage, htmlPayload), [])
maliciousNetworkOverview.handleNetworkLeave(maliciousNetwork)
assert.ok(Array.isArray(maliciousNetworkModalTitle))
assert.equal(textContent(maliciousNetworkModalTitle), `Leave ${htmlPayload}?`)
await maliciousNetworkOverview.handleNetworkConnect(maliciousNetwork)
assert.ok(Array.isArray(maliciousNetworkModalTitle))
assert.equal(textContent(maliciousNetworkModalTitle), `Joining ${htmlPayload}`)

const networkActionCalls = []
let networkActionPoll = null
let networkActionReloads = 0
const networkActionModals = []
const networkActionOverview = await loadView('overview', {
	networkJoin: async (networkId) => {
		networkActionCalls.push(`join:${networkId}`)
		return { ok: true }
	},
	networkList: async () => {
		networkActionCalls.push('list')
		const joined = networkActionCalls.filter((call) => call === 'list').length > 1
		return {
			ok: true,
			enrolled: true,
			machine: { networks: joined ? [ { id: 'network-2' } ] : [] },
			networks: [ { id: 'network-2', name: 'Studio network' } ]
		}
	}
}, {
	window: {
		location: { reload() { networkActionReloads += 1 } },
		setTimeout(callback) {
			networkActionPoll = callback
			return 31
		}
	},
	ui: {
		showModal(title) { networkActionModals.push(title) }
	}
})

await networkActionOverview.handleNetworkConnect({ id: 'network-2', name: 'Studio network' })
assert.deepEqual(networkActionCalls, [ 'join:network-2', 'list' ])
assert.equal(textContent(networkActionModals[0]), 'Joining Studio network')
assert.equal(typeof networkActionPoll, 'function')
await networkActionPoll()
assert.deepEqual(networkActionCalls, [ 'join:network-2', 'list', 'list' ])
assert.equal(networkActionReloads, 1)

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

const directTokenConnection = overview.render([
	{
		ok: true,
		running: true,
		token_present: true,
		core_installed: true,
		core_version: 'easytier-core 2.6.4'
	},
	{ ok: true, logged_in: false },
	{ ok: true, state: 'completed', percent: 100 },
	{ ok: true, interfaces: [ 'tun0' ], peers: [] }
])
const directTokenConnectionText = textContent(directTokenConnection)

assert.match(directTokenConnectionText, /Tunnel is active/)
assert.match(directTokenConnectionText, /Sign in to Console to manage networks/)
assert.doesNotMatch(directTokenConnectionText, /No networks joined/)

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

assert.equal(localStatusData.length, 5)
assert.equal(statusNetworkListCalls, 0)

let resumedConnectionTimer
const resumedConnectionOverview = await loadView('overview', {}, {
	window: {
		setTimeout(callback) {
			resumedConnectionTimer = callback
			return 16
		}
	}
})
const resumedConnectionPage = resumedConnectionOverview.render([
	{ ok: true, running: false, token_present: false, core_installed: true },
	{ ok: true, logged_in: true },
	{ ok: true, state: 'idle' },
	{ ok: false },
	{
		ok: true,
		operation_id: 'activation-resume',
		state: 'running',
		phase: 'service',
		kind: 'workspace'
	}
])
assert.match(textContent(resumedConnectionPage), /Starting EasyTier Pro and checking the connection/)
assert.equal(typeof resumedConnectionTimer, 'function')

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
assert.match(textContent(deferredPage), /No networks joined/)
assert.match(textContent(deferredPage), /Join Home network/)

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

const enrollmentChoiceCalls = []
let enrollmentChoiceBody = []
const reusableKeyId = '44444444-4444-4444-8444-444444444444'
const enrollmentChoiceOverview = await loadView('overview', {
	workspaceEnrollmentOptions: async (workspaceId) => {
		enrollmentChoiceCalls.push(`options:${workspaceId}`)
		return {
			ok: true,
			local_connection: false,
			current_key: {
				id: '33333333-3333-4333-8333-333333333333',
				display_name: 'This router',
				key_code: 'ET-LOCAL',
				reusable: false,
				pre_approved: true,
				used_count: 1
			},
			reusable_keys: [ {
				id: reusableKeyId,
				display_name: 'OpenWrt routers',
				key_code: 'ET-SHARED',
				reusable: true,
				pre_approved: true,
				used_count: 3
			} ]
		}
	},
	workspaceActivate: async (workspaceId, mode, keyId) => {
		enrollmentChoiceCalls.push(`activate:${workspaceId}:${mode}:${keyId}`)
		return { ok: true, operation_id: 'activation-1' }
	},
	connectionChangeStatus: async (operationId) => {
		enrollmentChoiceCalls.push(`status:${operationId}`)
		return { ok: true, state: 'completed', kind: 'workspace', needs_download: true }
	},
	downloadStart: async () => ({ ok: true }),
	downloadStatus: async () => ({ ok: true, state: 'running', percent: 1 })
}, {
	ui: {
		showModal(title, body) { enrollmentChoiceBody = body }
	}
})

enrollmentChoiceOverview.chooseWorkspace({
	tenants: [ { id: 'workspace-1', name: 'Home' } ]
})
await new Promise((resolve) => setImmediate(resolve))

assert.deepEqual(enrollmentChoiceCalls, [ 'options:workspace-1' ])
assert.match(textContent(enrollmentChoiceBody), /Restore this router's key/)
assert.match(textContent(enrollmentChoiceBody), /OpenWrt routers/)
assert.match(textContent(enrollmentChoiceBody), /Used 3 times/)
assert.match(textContent(enrollmentChoiceBody), /Create a reusable key/)
assert.match(textContent(enrollmentChoiceBody), /only this router/)
assert.doesNotMatch(textContent(enrollmentChoiceBody), /single-use, pre-approved/)

const enrollmentSelector = descendants(enrollmentChoiceBody, 'select')[0]
const enrollmentContinue = descendants(enrollmentChoiceBody, 'button')
	.find((button) => textContent(button).trim() === 'Continue')
enrollmentSelector.value = `existing:${reusableKeyId}`
await enrollmentContinue.attributes.click()
assert.equal(enrollmentChoiceCalls[1], `activate:workspace-1:existing:${reusableKeyId}`)
assert.equal(enrollmentChoiceCalls[2], 'status:activation-1')

const guidedCalls = []
const guidedOverview = await loadView('overview', {
	workspaceActivate: async (workspaceId) => {
		guidedCalls.push(`workspace:${workspaceId}`)
		return { ok: true, operation_id: 'activation-2' }
	},
	connectionChangeStatus: async (operationId) => {
		guidedCalls.push(`status:${operationId}`)
		return { ok: true, state: 'completed', kind: 'workspace', needs_download: true }
	},
	downloadStart: async () => {
		guidedCalls.push('download:start')
		return { ok: true }
	},
	downloadStatus: async () => ({ ok: true, state: 'running', percent: 1 })
})

await guidedOverview.activateWorkspace({ id: 'workspace-1', name: 'Home' })
assert.deepEqual(guidedCalls.slice(0, 3), [
	'workspace:workspace-1',
	'status:activation-2',
	'download:start'
])

let activationPollTimer
let activationPollBody = []
const activationPollCalls = []
const activationPollOverview = await loadView('overview', {
	workspaceActivate: async () => ({ ok: true, operation_id: 'activation-3' }),
	connectionChangeStatus: async () => {
		activationPollCalls.push('status')
		return activationPollCalls.length === 1
			? { ok: true, operation_id: 'activation-3', state: 'running', phase: 'service' }
			: { ok: true, operation_id: 'activation-3', state: 'completed', kind: 'workspace', needs_download: true }
	},
	downloadStart: async () => {
		activationPollCalls.push('download')
		return { ok: true }
	},
	downloadStatus: async () => ({ ok: true, state: 'running', percent: 1 })
}, {
	window: {
		setTimeout(callback) {
			activationPollTimer = callback
			return 24
		}
	},
	ui: {
		showModal(title, body) { activationPollBody = body }
	}
})

await activationPollOverview.activateWorkspace({ id: 'workspace-1', name: 'Home' })
assert.match(textContent(activationPollBody), /Starting EasyTier Pro and checking the connection/)
assert.equal(typeof activationPollTimer, 'function')
await activationPollTimer()
assert.deepEqual(activationPollCalls, [ 'status', 'status', 'download' ])

const backgroundConnectionCalls = []
let backgroundConnectionModals = 0
let backgroundConnectionTimer = null
const backgroundConnectionOverview = await loadView('overview', {
	downloadStart: async () => {
		backgroundConnectionCalls.push('download:start')
		return { ok: true }
	}
}, {
	window: {
		setTimeout(callback) {
			backgroundConnectionTimer = callback
			return 26
		}
	},
	ui: {
		showModal() { backgroundConnectionModals += 1 }
	}
})
backgroundConnectionOverview.connectionChangeInBackground = true
await backgroundConnectionOverview.finishConnectionChange({
	state: 'completed', kind: 'workspace', needs_download: true
})
assert.deepEqual(backgroundConnectionCalls, [ 'download:start' ])
assert.equal(backgroundConnectionOverview.setupInBackground, true)
assert.equal(backgroundConnectionModals, 0)
assert.equal(typeof backgroundConnectionTimer, 'function')

let backgroundReadyModals = 0
let backgroundReadyReload = null
const backgroundReadyOverview = await loadView('overview', {
	networkList: async () => {
		throw new Error('background completion must not open network setup')
	}
}, {
	window: {
		location: { reload() {} },
		setTimeout(callback) {
			backgroundReadyReload = callback
			return 27
		}
	},
	ui: {
		showModal() { backgroundReadyModals += 1 }
	}
})
backgroundReadyOverview.connectionChangeInBackground = true
await backgroundReadyOverview.finishConnectionChange({
	state: 'completed', kind: 'workspace', needs_download: false
})
assert.equal(backgroundReadyModals, 0)
assert.equal(typeof backgroundReadyReload, 'function')

const connectionRetryTimers = []
let connectionRetryCalls = 0
let connectionRetryNotifications = 0
let connectionRetryHiddenModals = 0
const connectionRetryOverview = await loadView('overview', {
	connectionChangeStatus: async () => {
		connectionRetryCalls += 1
		if (connectionRetryCalls <= 2)
			throw new Error('temporary status outage')
		return { ok: true, state: 'running', phase: 'service' }
	}
}, {
	window: {
		setTimeout(callback, delay) {
			connectionRetryTimers.push({ callback, delay })
			return connectionRetryTimers.length
		}
	},
	ui: {
		addNotification() { connectionRetryNotifications += 1 },
		hideModal() { connectionRetryHiddenModals += 1 }
	}
})
connectionRetryOverview.connectionChangeInBackground = true
connectionRetryOverview.connectionChangePageHost = element('div', {}, [])
await connectionRetryOverview.pollConnectionChange('activation-retry')
assert.equal(connectionRetryTimers[0].delay, 2000)
await connectionRetryTimers.shift().callback()
assert.equal(connectionRetryTimers[0].delay, 2000)
assert.equal(connectionRetryNotifications, 1)
await connectionRetryTimers.shift().callback()
assert.equal(connectionRetryTimers[0].delay, 1000)
assert.equal(connectionRetryCalls, 3)
assert.equal(connectionRetryHiddenModals, 0)

const directTokenCalls = []
let directTokenModalBody = []
let directTokenReloadTimer
const directTokenOverview = await loadView('overview', {
	connectToken: async (token, server) => {
		directTokenCalls.push(`connect:${token}:${server}`)
		return { ok: true, operation_id: 'activation-token' }
	},
	connectionChangeStatus: async (operationId) => {
		directTokenCalls.push(`status:${operationId}`)
		return { ok: true, state: 'completed', kind: 'token', needs_download: false }
	}
}, {
	window: {
		setTimeout(callback) {
			directTokenReloadTimer = callback
			return 25
		}
	},
	ui: {
		showModal(title, body) { directTokenModalBody = body }
	}
})

directTokenOverview.handleDirectConnect()
const directTokenInputs = descendants(directTokenModalBody, 'input')
directTokenInputs[0].value = 'temporary-device-token'
directTokenInputs[1].value = 'tcp://config.example.test:22020'
const directTokenConnect = descendants(directTokenModalBody, 'button')
	.find((button) => textContent(button).trim() === 'Connect')
await directTokenConnect.attributes.click()
assert.deepEqual(directTokenCalls, [
	'connect:temporary-device-token:tcp://config.example.test:22020',
	'status:activation-token'
])
assert.equal(directTokenInputs[0].value, '')
assert.equal(typeof directTokenReloadTimer, 'function')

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
let automaticNetworkPoll = null
let automaticNetworkReloads = 0
const automaticNetworkOverview = await loadView('overview', {
	workspaceActivate: async (workspaceId) => {
		automaticNetworkCalls.push(`workspace:${workspaceId}`)
		return { ok: true, operation_id: 'activation-4' }
	},
	connectionChangeStatus: async (operationId) => {
		automaticNetworkCalls.push(`status:${operationId}`)
		return { ok: true, state: 'completed', kind: 'workspace', needs_download: false }
	},
	networkList: async () => {
		automaticNetworkCalls.push('network:list')
		const listCalls = automaticNetworkCalls.filter((call) => call === 'network:list').length
		return {
			ok: true,
			enrolled: true,
			machine: { networks: listCalls >= 3 ? [ { id: 'network-1' } ] : [] },
			networks: [ { id: 'network-1', name: 'Home network' } ]
		}
	},
	networkJoin: async (networkId) => {
		automaticNetworkCalls.push(`network:${networkId}`)
		return { ok: true }
	}
}, {
	window: {
		location: { reload() { automaticNetworkReloads += 1 } },
		setTimeout(callback) {
			automaticNetworkPoll = callback
			return 23
		}
	}
})

await automaticNetworkOverview.activateWorkspace({ id: 'workspace-1', name: 'Home' })
assert.deepEqual(automaticNetworkCalls, [
	'workspace:workspace-1',
	'status:activation-4',
	'network:list',
	'network:network-1',
	'network:list'
])
assert.equal(typeof automaticNetworkPoll, 'function')
assert.equal(automaticNetworkReloads, 0)
await automaticNetworkPoll()
assert.deepEqual(automaticNetworkCalls.slice(-1), [ 'network:list' ])
assert.equal(automaticNetworkReloads, 1)

const networksView = await loadView('networks')
const networksPage = networksView.render([
	{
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
	},
	{
		ok: true,
		network_id: 'network-1',
		nodes: [
			{
				id: 'node-1',
				display_name: 'Branch router',
				hostname: 'branch-openwrt',
				ipv4_addr: '10.20.0.8',
				status: 'online',
				runtime_health_status: 'healthy',
				is_subnet_router: true
			},
			{
				id: 'node-2',
				hostname: 'laptop',
				ipv4_addr: '10.20.0.9',
				status: 'offline',
				runtime_health_status: 'unknown'
			}
		]
	}
])
const networksPageText = textContent(networksPage)

assert.match(networksPageText, /Network nodes/)
assert.deepEqual(descendants(networksPage, 'option').map((option) => textContent(option).trim()), [
	'Home network',
	'Studio network'
])
assert.equal(descendants(networksPage, 'table')
	.filter((table) => table.attributes.id === 'easytier-pro-node-table').length, 1)
assert.match(networksPageText, /Branch router/)
assert.match(networksPageText, /branch-openwrt/)
assert.match(networksPageText, /10\.20\.0\.8/)
assert.match(networksPageText, /Online/)
assert.match(networksPageText, /Subnet router/)
assert.match(networksPageText, /View details/)
assert.doesNotMatch(networksPageText, /Join Home|Leave Home|Join Studio|Leave Studio/)

let nodeDetailTitle = ''
let nodeDetailBody = []
const nodeDetailView = await loadView('networks', {}, {
	ui: {
		showModal(title, body) {
			nodeDetailTitle = title
			nodeDetailBody = body
		}
	}
})
const nodeDetailPage = nodeDetailView.render([
	{
		ok: true,
		enrolled: true,
		networks: [ { id: 'network-1', name: 'Home network', ipv4_cidr: '10.20.0.0/16' } ]
	},
	{
		ok: true,
		network_id: 'network-1',
		nodes: [ {
			id: 'node-1',
			display_name: 'Branch router',
			hostname: 'branch-openwrt',
			machine_id: '30426425-ae3f-4a05-ab01-2e609029f8a7',
			ipv4_addr: '10.20.0.8',
			dns_name: 'branch',
			status: 'online',
			runtime_health_status: 'healthy',
			os_distribution: 'OpenWrt',
			os_version: '24.10.8',
			version: '2.6.4',
			is_subnet_router: true,
			config_apply_status: 'applied',
			last_seen: '2026-08-08T01:02:03Z'
		} ]
	}
])
const showNodeDetails = descendants(nodeDetailPage, 'button')
	.find((button) => textContent(button).trim() === 'View details')

showNodeDetails.attributes.click()
const nodeDetailText = textContent(nodeDetailBody)
assert.equal(textContent(nodeDetailTitle), 'Branch router')
assert.match(nodeDetailText, /30426425-ae3f-4a05-ab01-2e609029f8a7/)
assert.match(nodeDetailText, /OpenWrt 24\.10\.8/)
assert.match(nodeDetailText, /2\.6\.4/)
assert.match(nodeDetailText, /Subnet router/)
assert.match(nodeDetailText, /2026-08-08T01:02:03Z/)
assert.match(nodeDetailText, /Close/)
assertNativeTables(nodeDetailBody, 'node detail dialog')

let unsafeNodeTitle = null
let unsafeNodeBody = []
const unsafeNodeView = await loadView('networks', {}, {
	ui: {
		showModal(title, body) {
			unsafeNodeTitle = title
			unsafeNodeBody = body
		}
	}
})
const unsafeNodePage = unsafeNodeView.render([
	{
		ok: true,
		enrolled: true,
		networks: [ { id: 'network-xss', name: htmlPayload } ]
	},
	{
		ok: true,
		network_id: 'network-xss',
		nodes: [ {
			id: 'node-xss',
			display_name: htmlPayload,
			hostname: htmlPayload,
			ipv4_addr: htmlPayload,
			os_distribution: htmlPayload,
			version: htmlPayload,
			status: 'online'
		} ]
	}
])
assert.deepEqual(unsafeScalarTextElements(unsafeNodePage, htmlPayload), [])
const unsafeNodeDetailsButton = descendants(unsafeNodePage, 'button')
	.find((button) => textContent(button).trim() === 'View details')
unsafeNodeDetailsButton.attributes.click()
assert.ok(Array.isArray(unsafeNodeTitle))
assert.equal(textContent(unsafeNodeTitle), htmlPayload)
assert.deepEqual(unsafeNodeBody.flatMap((item) => unsafeScalarTextElements(item, htmlPayload)), [])

let failedNodeDetailBody = []
const failedNodeView = await loadView('networks', {}, {
	ui: {
		showModal(title, body) { failedNodeDetailBody = body }
	}
})
const failedNodePage = failedNodeView.render([
	{
		ok: true,
		enrolled: true,
		networks: [ { id: 'network-1', name: 'Home network' } ]
	},
	{
		ok: true,
		network_id: 'network-1',
		nodes: [ {
			id: 'node-error',
			hostname: 'broken-router',
			status: 'error',
			connectivity_state: 'online',
			lifecycle_state: 'attach_pending',
			provisioning_state: 'run_error',
			runtime_health_status: 'repair_failed'
		} ]
	}
])
const failedNodeRow = descendants(failedNodePage, 'tr')
	.find((row) => textContent(row).includes('broken-router'))
assert.match(textContent(failedNodeRow), /Error/)
assert.doesNotMatch(textContent(failedNodeRow), /Online/)
const failedNodeDetailsButton = descendants(failedNodeRow, 'button')[0]
failedNodeDetailsButton.attributes.click()
const failedNodeDetailText = textContent(failedNodeDetailBody)
assert.match(failedNodeDetailText, /Needs attention/)
assert.match(failedNodeDetailText, /Joining/)
assert.match(failedNodeDetailText, /Failed/)

const networkNodeCalls = []
const switchableNetworksView = await loadView('networks', {
	networkList: async () => ({
		ok: true,
		enrolled: true,
		machine: { networks: [ { id: 'network-2' } ] },
		networks: [
			{ id: 'network-1', name: 'Home network' },
			{ id: 'network-2', name: 'Studio network' }
		]
	}),
	networkNodes: async (networkId) => {
		networkNodeCalls.push(networkId)
		return {
			ok: true,
			network_id: networkId,
			nodes: [ { id: `${networkId}-node`, hostname: `${networkId}-router`, status: 'online' } ]
		}
	}
})
const switchableNetworksData = await switchableNetworksView.load()
assert.deepEqual(networkNodeCalls, [ 'network-2' ])
const switchableNetworksPage = switchableNetworksView.render(switchableNetworksData)
const networkSelector = descendants(switchableNetworksPage, 'select')[0]
await networkSelector.attributes.change({ target: { value: 'network-1' } })
assert.deepEqual(networkNodeCalls, [ 'network-2', 'network-1' ])
assert.match(textContent(switchableNetworksPage), /network-1-router/)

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
	{ ok: true, logs: `easytier-pro: service ready ${htmlPayload}` }
])
const diagnosticsText = textContent(diagnosticsPage)

assert.match(diagnosticsText, /Diagnostics/)
assert.match(diagnosticsText, /Connection looks healthy/)
assert.match(diagnosticsText, /tun0/)
assert.match(diagnosticsText, /Recent activity/)
assert.deepEqual(unsafeScalarTextElements(diagnosticsPage, htmlPayload), [])
assertNativeTables(networksPage, 'network nodes page')
assertNativeTables(diagnosticsPage, 'diagnostics page')

console.log('ui behavior tests passed')
