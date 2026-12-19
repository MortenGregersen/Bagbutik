@testable import BagbutikDocsCollector
@testable import BagbutikGenerator
@testable import BagbutikSpecDecoder
import XCTest

final class ObjectSchemaRendererTests: XCTestCase {
    func testRenderingOptionalArraysWithSingleElementCompatibility() async throws {
        var referenceVersions = Property(type: .arrayOfSimple(.string()))
        referenceVersions.acceptsSingleArrayElement = true
        let breakdown = ObjectSchema(name: "PercentageBreakdown", url: "", properties: [
            "subSystemLabel": .init(type: .simple(.string())),
        ])
        var percentageBreakdown = Property(type: .arrayOfSubSchema(breakdown))
        percentageBreakdown.acceptsSingleArrayElement = true
        let schema = ObjectSchema(name: "Example", url: "", properties: [
            "referenceVersions": referenceVersions,
            "percentageBreakdown": percentageBreakdown,
            "ordinaryArray": .init(type: .arrayOfSimple(.string())),
        ])
        let renderer = ObjectSchemaRenderer(docsLoader: DocsLoader(schemaDocumentationById: [:]), shouldFormat: true)

        let rendered = try await renderer.render(objectSchema: schema, otherSchemas: [:])
        let normalizedSource = rendered.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")

        for (property, element) in [("referenceVersions", "String"), ("percentageBreakdown", "PercentageBreakdown")] {
            let decoding = """
            do {
                \(property) = try container.decodeIfPresent([\(element)].self, forKey: "\(property)")
            } catch DecodingError.typeMismatch(_, let context) where context.codingPath.count == container.codingPath.count + 1 {
                \(property) = try container.decodeIfPresent([\(element)].Element.self, forKey: "\(property)").map { [$0] }
            }
            """
            let expectedSource = decoding.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
            XCTAssertTrue(normalizedSource.contains(expectedSource), "Missing single-element decoding for \(property)")
            XCTAssertTrue(rendered.contains("public var \(property): [\(element)]?"))
            XCTAssertTrue(rendered.contains("try container.encodeIfPresent(\(property), forKey: \"\(property)\")"))
        }
        XCTAssertTrue(rendered.contains(#"ordinaryArray = try container.decodeIfPresent([String].self, forKey: "ordinaryArray")"#))
        XCTAssertFalse(rendered.contains(#"decodeIfPresent([String].Element.self, forKey: "ordinaryArray")"#))
    }
}
