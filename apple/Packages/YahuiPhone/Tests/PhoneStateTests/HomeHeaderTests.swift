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

    /// A home workspace on each runtime: the library gives a Home row per runtime, and each is in
    /// the section of the runtime it carries.
    @Test func homeIsInEachRuntimesSection() {
        let r1 = RuntimeInfo(id: "r1", backend: "herdr", sessionName: "default")
        let r2 = RuntimeInfo(id: "r2", backend: "herdr-core", sessionName: "nightly")
        let c = CatalogSnapshot(
            machineId: "m1", runtimes: [r1, r2],
            workspaces: [WorkspaceInfo(id: "h1", runtimeId: "r1", label: "home-a"), WorkspaceInfo(id: "h2", runtimeId: "r2", label: "home-b"),
                         WorkspaceInfo(id: "w2", runtimeId: "r2", label: "carousel")])
        func ws(_ id: String, _ rt: String, _ title: String) -> SidebarRow {
            SidebarRow(id: id, kind: .workspace, title: title, machineId: "m1", runtimeId: rt, workspaceId: id)
        }
        func home(_ rt: String, _ ws: SidebarRow) -> SidebarRow {
            SidebarRow(id: "m/home/\(rt)", kind: .home, title: "Home", machineId: "m1", runtimeId: rt, children: [ws])
        }
        let tree = SidebarTree(machines: [SidebarRow(id: "m", kind: .machine, title: "studio", machineId: "m1", children: [
            home("r1", ws("h1", "r1", "home-a")), home("r2", ws("h2", "r2", "home-b")),
            ws("w2", "r2", "carousel"),
        ])])
        let m = AppModel(storage: MemoryStorage())
        m.attach(StaticClient(catalogs: ["m1": c], tree: tree, machines: [MachineInfo(id: "m1", label: "studio", reachable: true)]))
        m.flushNow()
        let sections = HomeModel.sections(.machines, model: m)
        #expect(sections.map(\.detail) == ["herdr · default", "herdr-core · nightly"])
        #expect(sections.map { $0.rows.map(\.id) } == [["m/home/r1"], ["m/home/r2", "w2"]])
        #expect(sections.map { $0.rows[0].children.map(\.id) } == [["h1"], ["h2"]])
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
