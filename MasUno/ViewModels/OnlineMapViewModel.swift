import Observation
import SwiftUI

/// The Online view's camera and level: countries, one country's cities, and a city's lobbies (a
/// sheet over the cities). Lobby data comes from `GameStore` through `OnlineLobbies`.
@Observable
final class OnlineMapViewModel {
    enum Level: Equatable {
        /// One bubble per country.
        case countries
        /// The country's cities.
        case country(String)
    }

    var level = Level.countries
    var camera = OnlineCamera(center: CGPoint(x: 0.22, y: 0.34), width: 1000)
    /// The city whose lobbies are listed in the sheet.
    var listedCity: OnlineMapPlace?
    /// A city that just got a plan you posted: its bubble pulses for a moment.
    private(set) var highlightedCity: String?
    private(set) var size: CGSize = .zero
    /// Opened on your country yet. Until then the camera waits for the view's size and the places.
    private var hasOpened = false
    @ObservationIgnored private var lastDrag: CGSize = .zero
    @ObservationIgnored private var lastMagnification: CGFloat = 1
    /// A plan you posted before the view had a size: shown once it has one.
    @ObservationIgnored private var pendingFocus: (city: OnlineMapPlace, country: OnlineMapPlace, cities: [OnlineMapPlace])?

    /// The country whose cities are showing.
    var openCountry: String? {
        if case .country(let id) = level { return id }
        return nil
    }

    // MARK: Cameras

    /// Zoomed all the way out, the whole world fits across.
    var minimumWidth: CGFloat { max(size.width, 1) }
    /// Zoomed all the way in, about 7° of longitude across.
    var maximumWidth: CGFloat { max(size.width, 1) / 0.02 }

    /// Your country and its neighbors: where the Online view opens, and where recenter goes.
    func homeCamera(_ country: OnlineMapPlace) -> OnlineCamera {
        clamped(OnlineCamera(center: country.point, width: size.width / CGFloat((country.span ?? 0.2) * 2.2)))
    }

    /// One country, filling the screen, centered on its cities.
    func countryCamera(_ country: OnlineMapPlace, cities: [OnlineMapPlace]) -> OnlineCamera {
        let points = cities.isEmpty ? [country.point] : cities.map(\.point)
        let center = CGPoint(
            x: points.map(\.x).reduce(0, +) / CGFloat(points.count),
            y: points.map(\.y).reduce(0, +) / CGFloat(points.count)
        )
        return clamped(OnlineCamera(center: center, width: size.width / CGFloat(country.span ?? 0.2)))
    }

    /// Every country with a bubble on screen, with room around them; never closer than about half
    /// the world, so "World" always zooms out.
    func worldCamera(_ places: [OnlineMapPlace]) -> OnlineCamera {
        guard !places.isEmpty else { return clamped(OnlineCamera(center: CGPoint(x: 0.5, y: 0.5), width: minimumWidth)) }
        let xs = places.map(\.x), ys = places.map(\.y)
        let box = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        let across = max(box.width * 1.8, 0.45)
        var width = size.width / across
        // Tall boxes fit by height instead.
        let tall = box.height * 1.8 * OnlineDrawing.aspect
        if tall > 0 { width = min(width, size.height / tall) }
        return clamped(OnlineCamera(center: CGPoint(x: box.midX, y: box.midY), width: width))
    }

    private func clamped(_ camera: OnlineCamera) -> OnlineCamera {
        var camera = camera
        camera.width = min(max(camera.width, minimumWidth), maximumWidth)
        camera.center.y = min(max(camera.center.y, 0), 1)
        return camera
    }

    // MARK: Intents

    /// The view's size arrived or changed. The first time there's a size and a home country, the
    /// camera opens on it, without animating.
    func sizeChanged(_ size: CGSize, home: OnlineMapPlace?) {
        let resized = self.size != .zero && self.size != size
        self.size = size
        if resized { camera = clamped(camera) }
        if let pending = pendingFocus, size.width > 0, size.height > 0 {
            pendingFocus = nil
            level = .country(pending.country.id)
            camera = countryCamera(pending.country, cities: pending.cities)
            highlight(pending.city)
        }
        openIfNeeded(home: home)
    }

    func openIfNeeded(home: OnlineMapPlace?) {
        guard !hasOpened, size.width > 0, size.height > 0, let home else { return }
        camera = homeCamera(home)
        hasOpened = true
    }

    /// A country's bubble: zoom into its cities.
    func showCountry(_ country: OnlineMapPlace, cities: [OnlineMapPlace]) {
        level = .country(country.id)
        withAnimation(.cameraMove) { camera = countryCamera(country, cities: cities) }
    }

    /// A city's bubble: its lobbies.
    func showCity(_ city: OnlineMapPlace) {
        listedCity = city
    }

    /// "World": every country.
    func showWorld(_ places: [OnlineMapPlace]) {
        level = .countries
        withAnimation(.cameraMove) { camera = worldCamera(places) }
    }

    /// Recenter: back to your own country.
    func recenter(home: OnlineMapPlace?) {
        guard let home else { return }
        level = .countries
        withAnimation(.cameraMove) { camera = homeCamera(home) }
    }

    /// You posted an online plan: show its country's cities and make its city pulse.
    func focus(city: OnlineMapPlace, in country: OnlineMapPlace, cities: [OnlineMapPlace]) {
        hasOpened = true
        listedCity = nil
        guard size.width > 0, size.height > 0 else {
            pendingFocus = (city, country, cities)
            return
        }
        showCountry(country, cities: cities)
        highlight(city)
    }

    private func highlight(_ city: OnlineMapPlace) {
        highlightedCity = city.id
        Task {
            try? await Task.sleep(for: .seconds(3))
            if highlightedCity == city.id { highlightedCity = nil }
        }
    }

    /// Pans with a finger. Each change moves the camera by what moved since the last one, so a
    /// pinch at the same time composes with it.
    func dragChanged(_ translation: CGSize) {
        let delta = CGSize(width: translation.width - lastDrag.width, height: translation.height - lastDrag.height)
        lastDrag = translation
        camera.center.x -= delta.width / camera.width
        camera.center.y = min(max(camera.center.y - delta.height / camera.height, 0), 1)
    }

    func dragEnded() { lastDrag = .zero }

    /// Pinches around `anchor`, the point between the fingers, which stays where it is. Zooming out
    /// of a country goes back to the countries.
    func magnifyChanged(_ magnification: CGFloat, anchor: CGPoint, country: OnlineMapPlace?) {
        let factor = magnification / max(lastMagnification, 0.01)
        lastMagnification = magnification
        let before = camera
        let width = min(max(before.width * factor, minimumWidth), maximumWidth)
        let offset = CGPoint(x: anchor.x - size.width / 2, y: anchor.y - size.height / 2)
        let pinned = CGPoint(x: before.center.x + offset.x / before.width, y: before.center.y + offset.y / before.height)
        camera.width = width
        camera.center = CGPoint(x: pinned.x - offset.x / width, y: min(max(pinned.y - offset.y / camera.height, 0), 1))
        if let country, openCountry != nil, width < size.width / CGFloat(country.span ?? 0.2) * 0.6 {
            level = .countries
        }
    }

    func magnifyEnded() { lastMagnification = 1 }
}
