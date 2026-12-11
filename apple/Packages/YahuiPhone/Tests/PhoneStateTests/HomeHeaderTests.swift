import AppState
import Foundation
import Testing
@testable import PhoneState

/// A machine's section title is its name alone; a machine with two runtimes has one section per
/// runtime, which carries the runtime and its instance apart (`HomeSection.detail`: a second line in
/// the iPad's sidebar, joined after the name on iPhone Home).
@MainActor @Suite struct HomeHeaderTests {
    @Test func aRuntimeIsTheHeadersSecondLine() {
        let r1 = RuntimeInfo(id: "r1", backend: "herdr", sessionName: "default")
        let r2 = RuntimeInfo(id: "r2", backend: "herdr-core", sessionName: "nightly")
        let c = CatalogSnapshot(
            machineId: "m1", runtimes: [r1, r2],
            workspaces: [WorkspaceInfo(id: "w1", runtimeId: "r1", label: "meadow"),
                         WorkspaceInfo(id: "w2", runtimeId: "r2", label: "carousel")])
        let name = "build-box-in-the-north-rack"
        let tree = SidebarTree(machines: [SidebarRow(id: "m", kind: .machine, title: name, machineId: "m1", children: [
            SidebarRow(id: "w1", kind: .workspace, title: "meadow", machineId: "m1", runtimeId: "r1", workspaceId: "w1"),
            SidebarRow(id: "w2", kind: .workspace, title: "carousel", machineId: "m1", runtimeId: "r2", workspaceId: "w2"),
        ])])
        let m = AppModel(storage: MemoryStorage())
        m.attach(StaticClient(catalogs: ["m1": c], tree: tree, machines: [MachineInfo(id: "m1", label: name, reachable: true)]))
        m.flushNow()
        let sections = HomeModel.sections(.machines, model: m)
        #expect(sections.map(\.title) == [name, name], "the machine's name alone, never joined to the runtime")
        #expect(sections.map(\.detail) == ["herdr · default", "herdr-core · nightly"])
        #expect(sections.map(\.machineId) == ["m1", "m1"])
    }

    @Test func oneRuntimeHasNoSecondLine() {
        let c = CatalogSnapshot(machineId: "m1", runtimes: [RuntimeInfo(id: "r1", backend: "herdr", sessionName: "default")],
                                workspaces: [WorkspaceInfo(id: "w1", runtimeId: "r1", label: "meadow")])
        let tree = SidebarTree(machines: [SidebarRow(id: "m", kind: .machine, title: "studio", machineId: "m1", children: [
            SidebarRow(id: "w1", kind: .workspace, title: "meadow", machineId: "m1", runtimeId: "r1", workspaceId: "w1"),
        ])])
        let m = AppModel(storage: MemoryStorage())
        m.attach(StaticClient(catalogs: ["m1": c], tree: tree, machines: [MachineInfo(id: "m1", label: "studio", reachable: true)]))
        m.flushNow()
        let sections = HomeModel.sections(.machines, model: m)
        #expect(sections.map(\.title) == ["studio"])
        #expect(sections.map(\.detail) == [nil])
    }
}
