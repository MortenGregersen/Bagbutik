import BagbutikCore
import BagbutikModelsShared
import BagbutikReporting
import BagbutikReportingModels
import Foundation
import XCTest

final class BagbutikReportingIntegrationTests: XCTestCase {
    func testPublicSalesReportRequestHasExpectedEndpoint() {
        let request = Request<Gzip, ErrorResponse>.getSalesReportsV1(filters: [
            .vendorNumber(["12345678"]),
            .reportType([.sales]),
            .reportSubType([.summary]),
            .frequency([.daily]),
        ])

        XCTAssertEqual(request.path, "/v1/salesReports")
        XCTAssertEqual(request.method, .get)
    }

    func testAnalyticsReportResponseDecodesReportMetadata() throws {
        let json = #"""
        {
          "data": {
            "type": "analyticsReports",
            "id": "report-1",
            "attributes": {
              "category": "PERFORMANCE",
              "name": "App Performance"
            }
          },
          "links": {
            "self": "https://api.appstoreconnect.apple.com/v1/analyticsReports/report-1"
          }
        }
        """#

        let response = try JSONDecoder().decode(AnalyticsReportResponse.self, from: Data(json.utf8))

        XCTAssertEqual(response.data.attributes?.category, .performance)
        XCTAssertEqual(response.data.attributes?.name, "App Performance")
    }

    func testReportingEndpointsUseTheExpectedResponseTypes() {
        let appMetrics: Request<XcodeMetrics, ErrorResponse> = .listPerfPowerMetricsForAppV1(id: "app")
        let buildMetrics: Request<XcodeMetrics, ErrorResponse> = .listPerfPowerMetricsForBuildV1(id: "build")
        let overview: Request<XcodeOverview, ErrorResponse> = .listPerformanceOverviewsForAppV1(id: "app")

        XCTAssertEqual(appMetrics.path, "/v1/apps/app/perfPowerMetrics")
        XCTAssertEqual(buildMetrics.path, "/v1/builds/build/perfPowerMetrics")
        XCTAssertEqual(overview.path, "/v1/apps/app/performanceOverviews")
    }

    func testReportingResponsesDecodeLiveArrayShapes() throws {
        let insights = #"{"regressions":[{"referenceVersions":["1.0","1.1"]}]}"#
        let datasets = #"[{"points":[{"percentageBreakdown":[{"subSystemLabel":"Processing","value":60},{"subSystemLabel":"Networking","value":40}]}]}]"#
        let metricsJSON = """
        {"insights":\(insights),"productData":[{"metricCategories":[{"metrics":[{"datasets":\(datasets)}]}]}]}
        """
        let overviewJSON = """
        {"insights":\(insights),"categories":[{"sections":[{"datasets":\(datasets)}]}]}
        """
        let metrics = try JSONDecoder().decode(XcodeMetrics.self, from: Data(metricsJSON.utf8))
        let overview = try JSONDecoder().decode(XcodeOverview.self, from: Data(overviewJSON.utf8))
        let metricsPoint = metrics.productData?.first?.metricCategories?.first?.metrics?.first?.datasets?.first?.points?.first
        let overviewPoint = overview.categories?.first?.sections?.first?.datasets?.first?.points?.first

        XCTAssertEqual(metrics.insights?.regressions?.first?.referenceVersions, ["1.0", "1.1"])
        XCTAssertEqual(overview.insights?.regressions?.first?.referenceVersions, ["1.0", "1.1"])
        XCTAssertEqual(metricsPoint?.percentageBreakdown?.map(\.subSystemLabel), ["Processing", "Networking"])
        XCTAssertEqual(overviewPoint?.percentageBreakdown?.map(\.value), [60, 40])
    }

    func testReportingModelsDecodePreviouslyEncodedSingleValues() throws {
        let decoder = JSONDecoder()
        let insight = try decoder.decode(MetricsInsight.self, from: Data(#"{"referenceVersions":"1.0"}"#.utf8))
        let pointJSON = Data(#"{"percentageBreakdown":{"subSystemLabel":"Processing","value":60}}"#.utf8)
        let metricsPoint = try decoder.decode(XcodeMetrics.ProductData.MetricCategories.Metrics.Datasets.Points.self, from: pointJSON)
        let overviewPoint = try decoder.decode(XcodeOverview.Categories.Sections.Datasets.Points.self, from: pointJSON)

        XCTAssertEqual(insight.referenceVersions, ["1.0"])
        XCTAssertEqual(metricsPoint.percentageBreakdown?.map(\.value), [60])
        XCTAssertEqual(overviewPoint.percentageBreakdown?.map(\.subSystemLabel), ["Processing"])
    }
}
