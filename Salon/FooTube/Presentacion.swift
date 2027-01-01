import UIKit

// FooTube recupera su barra de pestañas cuando tvOS la esconde. Suelta, la
// busca en la raíz de la app; en Salón está en una pantalla abierta encima.
extension UIViewController {
    /// Esta pantalla y las que tiene abiertas encima, de abajo arriba.
    var conLoPresentado: [UIViewController] {
        Array(sequence(first: self, next: \.presentedViewController))
    }

    /// No hay nada abierto por encima de esta.
    var estaDelante: Bool {
        guard let encima = view.window?.rootViewController?.conLoPresentado.last else { return false }
        return view.isDescendant(of: encima.view)
    }
}
