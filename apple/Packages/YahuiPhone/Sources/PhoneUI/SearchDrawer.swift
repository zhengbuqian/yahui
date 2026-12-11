#if os(iOS)
import SwiftUI
import UIKit

/// A Home list's search field starts hidden under the navigation bar and is
/// pulled down from the top of the list, as in the system's lists. SwiftUI's
/// `navigationBarDrawer(displayMode: .automatic)` only hides the field once
/// the list scrolls: at rest after launch it showed. So once, when the list
/// first appears at its top with an empty, inactive field, the list's scroll
/// view is moved by the field's height, which is the scroll that hides it;
/// from then on the field is UIKit's (a pull-down shows it, scrolling hides it).
/// `settles` (the iPad's sidebar card): there the bar takes the field out of
/// the list's inset instead of shrinking with the scroll, and UIKit keeps the
/// distance scrolled, which put the first rows under the bar; once the inset
/// has dropped by the field's height, the list's top goes to the inset's top.
struct SearchDrawerHidden: UIViewControllerRepresentable {
    var settles = false

    func makeUIViewController(context: Context) -> Hook {
        let hook = Hook()
        hook.settles = settles
        return hook
    }

    func updateUIViewController(_ controller: Hook, context: Context) { controller.settles = settles }

    final class Hook: UIViewController {
        var settles = false
        private var done = false
        /// Until the inset drops by the field's height or the list is touched.
        private var settle: NSKeyValueObservation?

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            collapse()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            collapse()
            // SwiftUI may give the navigation item its search field after this view appears.
            Task { @MainActor [weak self] in self?.collapse() }
        }

        private func collapse() {
            guard !done, view.window != nil else { return }
            // The list's controller: the one whose navigation item carries the search field.
            var owner: UIViewController? = parent
            while let o = owner, o.navigationItem.searchController == nil { owner = o.parent }
            guard let owner, let search = owner.navigationItem.searchController,
                  let list = Self.scrollView(in: owner.view) else { return }
            let bar = search.searchBar
            guard bar.window != nil, bar.frame.height > 0 else { return }
            done = true
            guard !search.isActive, (bar.text ?? "").isEmpty,
                  abs(list.contentOffset.y + list.adjustedContentInset.top) < 1 else { return }
            let inset = list.adjustedContentInset.top, height = bar.frame.height
            list.setContentOffset(CGPoint(x: list.contentOffset.x, y: list.contentOffset.y + height), animated: false)
            guard settles else { return }
            settle = list.observe(\.contentOffset) { [weak self] list, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if list.isTracking { self.settle?.invalidate(); return }
                    guard list.adjustedContentInset.top <= inset - height + 1 else { return }
                    self.settle?.invalidate()
                    // After UIKit's own move of the offset, which this change is part of.
                    DispatchQueue.main.async {
                        let top = list.adjustedContentInset.top
                        guard !list.isTracking, abs(list.contentOffset.y + top) > 1 else { return }
                        list.setContentOffset(CGPoint(x: list.contentOffset.x, y: -top), animated: false)
                    }
                }
            }
        }

        /// The first scroll view under `v`, breadth first (the list's collection view).
        static func scrollView(in v: UIView) -> UIScrollView? {
            var queue = [v]
            while !queue.isEmpty {
                let s = queue.removeFirst()
                if let sv = s as? UIScrollView { return sv }
                queue += s.subviews
            }
            return nil
        }
    }
}
#endif
