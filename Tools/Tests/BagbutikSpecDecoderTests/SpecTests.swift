@testable import BagbutikSpecDecoder
import XCTest

final class SpecTests: XCTestCase {
    func testPerformanceReportingPatchesCorrectArrayShapesAndAreIdempotent() throws {
        let breakdown = ObjectSchema(name: "PercentageBreakdown", url: "https://example.invalid/breakdown", properties: [
            "subSystemLabel": .init(type: .simple(.string())),
            "value": .init(type: .simple(.init(type: "Double"))),
        ])
        let referenceVersions = Property(type: .simple(.string()))
        let percentageBreakdown = Property(type: .schema(breakdown))
        var spec = try Spec(paths: [:], components: .init(schemas: performanceReportingSchemas(
            referenceVersions: referenceVersions,
            percentageBreakdown: percentageBreakdown)))

        var expectedReferenceVersions = Property(type: .arrayOfSimple(.string()))
        expectedReferenceVersions.acceptsSingleArrayElement = true
        var expectedPercentageBreakdown = Property(type: .arrayOfSubSchema(breakdown))
        expectedPercentageBreakdown.acceptsSingleArrayElement = true
        let expected = performanceReportingSchemas(
            referenceVersions: expectedReferenceVersions,
            percentageBreakdown: expectedPercentageBreakdown)
        let patchedLocations: [Spec.Location] = [
            .topLevel(schemaName: "MetricsInsight"),
            .topLevel(schemaName: "xcodeMetrics"),
            .topLevel(schemaName: "xcodeOverview"),
        ]

        try spec.applyManualPatches()

        // Compare the entire schemas to also check that the nested object fields and sibling
        // properties survive the corrections.
        XCTAssertEqual(spec.components.schemas, expected)
        XCTAssertEqual(spec.patchedSchemasWithLocation.map(\.location), patchedLocations)
        let patches = spec.patchedSchemasWithLocation

        try spec.applyManualPatches()

        XCTAssertEqual(spec.components.schemas, expected)
        XCTAssertEqual(spec.patchedSchemasWithLocation, patches)
    }

    func testPerformanceReportingPatchesLeaveUnexpectedSchemaShapesIntact() throws {
        var schemas = performanceReportingSchemas(
            referenceVersions: .init(type: .simple(.string())),
            percentageBreakdown: .init(type: .simple(.string())))
        schemas["MetricsInsight"] = .object(.init(name: "MetricsInsight", url: "", properties: [
            "metric": .init(type: .simple(.string())),
        ]))
        schemas["xcodeMetrics"] = .object(.init(name: "XcodeMetrics", url: "", properties: [
            "productData": .init(type: .simple(.string())),
        ]))
        var spec = try Spec(paths: [:], components: .init(schemas: schemas))

        try spec.applyManualPatches()

        XCTAssertEqual(spec.components.schemas, schemas)
        XCTAssertTrue(spec.patchedSchemasWithLocation.isEmpty)
    }

    private func performanceReportingSchemas(referenceVersions: Property, percentageBreakdown: Property) -> [String: Schema] {
        let version = Property(type: .simple(.string()))
        let points = ObjectSchema(name: "Points", url: "", properties: [
            "percentageBreakdown": percentageBreakdown,
            "value": .init(type: .simple(.init(type: "Double"))),
            "version": version,
        ])
        let datasets = ObjectSchema(name: "Datasets", url: "", properties: [
            "points": .init(type: .arrayOfSubSchema(points)),
        ])
        let metrics = ObjectSchema(name: "Metrics", url: "", properties: [
            "datasets": .init(type: .arrayOfSubSchema(datasets)),
        ])
        let metricCategories = ObjectSchema(name: "MetricCategories", url: "", properties: [
            "metrics": .init(type: .arrayOfSubSchema(metrics)),
        ])
        let productData = ObjectSchema(name: "ProductData", url: "", properties: [
            "metricCategories": .init(type: .arrayOfSubSchema(metricCategories)),
        ])
        let sections = ObjectSchema(name: "Sections", url: "", properties: [
            "datasets": .init(type: .arrayOfSubSchema(datasets)),
        ])
        let categories = ObjectSchema(name: "Categories", url: "", properties: [
            "sections": .init(type: .arrayOfSubSchema(sections)),
        ])
        return [
            "MetricsInsight": .object(.init(name: "MetricsInsight", url: "", properties: [
                "referenceVersions": referenceVersions,
                "latestVersion": version,
            ])),
            "xcodeMetrics": .object(.init(name: "XcodeMetrics", url: "", properties: [
                "productData": .init(type: .arrayOfSubSchema(productData)),
                "version": version,
            ])),
            "xcodeOverview": .object(.init(name: "XcodeOverview", url: "", properties: [
                "categories": .init(type: .arrayOfSubSchema(categories)),
                "version": version,
            ])),
        ]
    }

    func testPatchBundleIdCapabilitiesPreservesFieldsAndOtherEndpoints() throws {
        let capabilitiesPath = "/v1/bundleIds/{id}/bundleIdCapabilities"
        let relationshipPath = "/v1/bundleIds/{id}/relationships/bundleIdCapabilities"
        let limit = Operation.Parameter.limit(name: "limit", documentation: "Maximum resources per page", maximum: 200)
        let fields = Operation.Parameter.fields(name: "bundleIdCapabilities", type: .enum(type: "string", values: ["capabilityType", "settings"]), deprecated: false, documentation: "Fields to return")
        let operation = Operation(
            id: "bundleIds_bundleIdCapabilities_getToManyRelated",
            name: "listBundleIdCapabilitiesForBundleId",
            method: .get,
            parameters: [fields, limit],
            successResponseType: "BundleIdCapabilitiesWithoutIncludesResponse",
            errorResponseType: "ErrorResponse")
        let paths = Dictionary(uniqueKeysWithValues: [capabilitiesPath, relationshipPath, "/v1/bundleIds"].map { path in
            (path, Path(path: path, info: .init(mainType: "BundleId", version: "V1", isRelationship: true), operations: [operation]))
        })
        var spec = try Spec(paths: paths, components: .init(schemas: [:]))

        try spec.applyManualPatches()
        // Applying the patch again must preserve the same parameters.
        try spec.applyManualPatches()

        XCTAssertEqual(spec.paths[capabilitiesPath]?.operations.first?.parameters, [fields])
        XCTAssertEqual(spec.paths[relationshipPath]?.operations.first?.parameters, [fields, limit])
        XCTAssertEqual(spec.paths["/v1/bundleIds"]?.operations.first?.parameters, [fields, limit])
    }

    func testFlattenIdenticalSchemas_InEndpoints() throws {
        let specString = """
        {
            "paths": {
                "/v1/profiles" : {
                    "get" : {
                        "tags" : [ "Profiles" ],
                        "operationId" : "profiles_getCollection",
                        "parameters" : [ {
                            "name" : "filter[profileType]",
                            "in" : "query",
                            "description" : "filter by attribute 'profileType'",
                            "schema" : {
                                "type" : "array",
                                "items" : {
                                    "type" : "string",
                                    "enum" : [ "IOS_APP_DEVELOPMENT", "IOS_APP_STORE", "IOS_APP_ADHOC", "IOS_APP_INHOUSE", "MAC_APP_DEVELOPMENT", "MAC_APP_STORE", "MAC_APP_DIRECT", "TVOS_APP_DEVELOPMENT", "TVOS_APP_STORE", "TVOS_APP_ADHOC", "TVOS_APP_INHOUSE", "MAC_CATALYST_APP_DEVELOPMENT", "MAC_CATALYST_APP_STORE", "MAC_CATALYST_APP_DIRECT" ]
                                }
                            },
                            "style" : "form",
                            "explode" : false,
                            "required" : false
                        }, {
                            "name" : "filter[preReleaseVersion.platform]",
                            "in" : "query",
                            "description" : "filter by attribute 'preReleaseVersion.platform'",
                            "schema" : {
                                "type" : "array",
                                "items" : {
                                    "type" : "string",
                                    "enum" : [ "IOS", "MAC_OS", "TV_OS" ]
                                }
                            },
                            "style" : "form",
                            "explode" : false,
                            "required" : false
                        } ],
                        "responses" : {
                            "400" : {
                                "description" : "Parameter error(s)",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/ErrorResponse"
                                        }
                                    }
                                }
                            },
                            "403" : {
                                "description" : "Forbidden error",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/ErrorResponse"
                                        }
                                    }
                                }
                            },
                            "200" : {
                                "description" : "List of Profiles",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/ProfilesResponse"
                                        }
                                    }
                                }
                            }
                        }
                    }
                },
                "/v1/backgroundAssets/{id}/versions" : {
                    "get" : {
                        "tags" : [ "BackgroundAssets" ],
                        "operationId" : "backgroundAssets_versions_getToManyRelated",
                        "parameters" : [ {
                            "name" : "filter[state]",
                            "in" : "query",
                            "description" : "filter by attribute 'state'",
                            "schema" : {
                                "type" : "array",
                                "items" : {
                                    "type" : "string",
                                    "enum" : [ "AWAITING_UPLOAD", "PROCESSING", "FAILED", "COMPLETE" ]
                                }
                            },
                            "style" : "form",
                            "explode" : false
                        } ],
                        "responses" : {
                            "400" : {
                                "description" : "Parameter error(s)",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/ErrorResponse"
                                        }
                                    }
                                }
                            },
                            "404" : {
                                "description" : "Not found error",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/ErrorResponse"
                                        }
                                    }
                                }
                            },
                            "200" : {
                                "description" : "List of BackgroundAssetVersions",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/BackgroundAssetVersionsResponse"
                                        }
                                    }
                                }
                            },
                        }
                    },
                    "parameters" : [ {
                        "name" : "id",
                        "in" : "path",
                        "description" : "the id of the requested resource",
                        "schema" : {
                            "type" : "string"
                        },
                        "style" : "simple",
                        "required" : true
                    } ]
                }
            },
            "components": {
                "schemas": {
                    "Profile" : {
                        "type" : "object",
                        "title" : "Profile",
                        "properties" : {
                            "type" : {
                                "type" : "string",
                                "enum" : [ "profiles" ]
                            },
                            "attributes" : {
                                "type" : "object",
                                "properties" : {
                                    "profileType" : {
                                        "type" : "string",
                                        "enum" : [ "IOS_APP_DEVELOPMENT", "IOS_APP_STORE", "IOS_APP_ADHOC", "IOS_APP_INHOUSE", "MAC_APP_DEVELOPMENT", "MAC_APP_STORE", "MAC_APP_DIRECT", "TVOS_APP_DEVELOPMENT", "TVOS_APP_STORE", "TVOS_APP_ADHOC", "TVOS_APP_INHOUSE", "MAC_CATALYST_APP_DEVELOPMENT", "MAC_CATALYST_APP_STORE", "MAC_CATALYST_APP_DIRECT" ]
                                    }
                                }
                            }
                        }
                    },
                    "Platform" : {
                        "type" : "string",
                        "enum" : [ "IOS", "MAC_OS", "TV_OS" ]
                    },
                    "BackgroundAssetVersionState" : {
                        "type" : "string",
                        "enum" : [ "AWAITING_UPLOAD", "PROCESSING", "FAILED", "COMPLETE" ]
                    },
                    "BuildUploadState": {
                        "type": "string",
                        "enum": [ "AWAITING_UPLOAD", "PROCESSING", "FAILED", "COMPLETE" ]
                    }
                }
            }
        }
        """
        let jsonDecoder = JSONDecoder()
        var spec = try jsonDecoder.decode(Spec.self, from: specString.data(using: .utf8)!)
        spec.flattenIdenticalSchemas()
        guard let operation = spec.paths["/v1/profiles"]?.operations[0],
              case .filter(_, let profileType, _, _) = operation.parameters?[0],
              case .simple(let profileTypeSimpleType) = profileType,
              case .filter(_, let platform, _, _) = operation.parameters?[1],
              case .simple(let platformSimpleType) = platform
        else {
            XCTFail(); return
        }
        XCTAssertEqual(profileTypeSimpleType.type, "Profile.Attributes.ProfileType")
        XCTAssertEqual(platformSimpleType.type, "Platform")
        guard let assetVersionsOperation = spec.paths["/v1/backgroundAssets/{id}/versions"]?.operations[0],
              case .filter(_, let state, _, _) = assetVersionsOperation.parameters?[0],
              case .simple(let stateSimpleType) = state else {
            XCTFail(); return
        }
        XCTAssertEqual(stateSimpleType.type, "BackgroundAssetVersionState")
    }

    func testFlattenIdenticalSchemas_InModels() throws {
        let specString = """
        {
            "paths": {},
            "components": {
                "schemas": {
                    "ProfileCreateRequest" : {
                        "type" : "object",
                        "title" : "ProfileCreateRequest",
                        "properties" : {
                            "data" : {
                                "type" : "object",
                                "properties" : {
                                    "type" : {
                                        "type" : "string",
                                        "enum" : [ "profiles" ]
                                    },
                                    "attributes" : {
                                        "type" : "object",
                                        "properties" : {
                                            "profileType" : {
                                                "type" : "string",
                                                "enum" : [ "IOS_APP_DEVELOPMENT", "IOS_APP_STORE", "IOS_APP_ADHOC", "IOS_APP_INHOUSE", "MAC_APP_DEVELOPMENT", "MAC_APP_STORE", "MAC_APP_DIRECT", "TVOS_APP_DEVELOPMENT", "TVOS_APP_STORE", "TVOS_APP_ADHOC", "TVOS_APP_INHOUSE", "MAC_CATALYST_APP_DEVELOPMENT", "MAC_CATALYST_APP_STORE", "MAC_CATALYST_APP_DIRECT" ]
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    },
                    "Profile" : {
                        "type" : "object",
                        "title" : "Profile",
                        "properties" : {
                            "type" : {
                                "type" : "string",
                                "enum" : [ "profiles" ]
                            },
                            "attributes" : {
                                "type" : "object",
                                "properties" : {
                                    "profileType" : {
                                        "type" : "string",
                                        "enum" : [ "IOS_APP_DEVELOPMENT", "IOS_APP_STORE", "IOS_APP_ADHOC", "IOS_APP_INHOUSE", "MAC_APP_DEVELOPMENT", "MAC_APP_STORE", "MAC_APP_DIRECT", "TVOS_APP_DEVELOPMENT", "TVOS_APP_STORE", "TVOS_APP_ADHOC", "TVOS_APP_INHOUSE", "MAC_CATALYST_APP_DEVELOPMENT", "MAC_CATALYST_APP_STORE", "MAC_CATALYST_APP_DIRECT" ]
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        """
        let jsonDecoder = JSONDecoder()
        var spec = try jsonDecoder.decode(Spec.self, from: specString.data(using: .utf8)!)
        spec.flattenIdenticalSchemas()
        guard case .object(let profileCreateRequest) = spec.components.schemas["ProfileCreateRequest"],
              case .schema(let dataSchema) = profileCreateRequest.properties["data"]?.type,
              case .objectSchema(let dataAttributesSchema) = dataSchema.subSchemas.filter({ $0.name == "Attributes" }).first,
              case .schemaRef(let typeSchemaRef) = dataAttributesSchema.properties["profileType"]?.type
        else {
            XCTFail(); return
        }
        XCTAssertEqual(typeSchemaRef, "Profile.Attributes.ProfileType")
    }

    func testFlattenIdenticalSchemas_PreservesClearableOnAppClipAdvancedExperienceUpdateRequestBusinessCategory() throws {
        let specString = """
        {
            "paths": {},
            "components": {
                "schemas": {
                    "AppClipAdvancedExperience": {
                        "type": "object",
                        "title": "AppClipAdvancedExperience",
                        "properties": {
                            "attributes": {
                                "type": "object",
                                "properties": {
                                    "businessCategory": {
                                        "type": "string",
                                        "enum": [ "AUTOMOTIVE", "FINANCE" ]
                                    }
                                }
                            }
                        }
                    },
                    "AppClipAdvancedExperienceUpdateRequest": {
                        "type": "object",
                        "title": "AppClipAdvancedExperienceUpdateRequest",
                        "properties": {
                            "data": {
                                "type": "object",
                                "properties": {
                                    "type": {
                                        "type": "string",
                                        "enum": [ "appClipAdvancedExperiences" ]
                                    },
                                    "id": {
                                        "type": "string"
                                    },
                                    "attributes": {
                                        "type": "object",
                                        "properties": {
                                            "businessCategory": {
                                                "type": "string",
                                                "enum": [ "AUTOMOTIVE", "FINANCE" ]
                                            },
                                            "place": {
                                                "type": "object",
                                                "properties": {
                                                    "names": {
                                                        "type": "array",
                                                        "items": {
                                                            "type": "string"
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                },
                                "required": [ "id", "type" ]
                            }
                        },
                        "required": [ "data" ]
                    }
                }
            }
        }
        """

        let jsonDecoder = JSONDecoder()
        var spec = try jsonDecoder.decode(Spec.self, from: specString.data(using: .utf8)!)

        try spec.applyManualPatches()
        spec.flattenIdenticalSchemas()

        guard case .object(let appClipAdvancedExperienceUpdateRequestSchema) = spec.components.schemas["AppClipAdvancedExperienceUpdateRequest"],
              let appClipAdvancedExperienceUpdateRequestDataSchema: ObjectSchema = appClipAdvancedExperienceUpdateRequestSchema.subSchemas.compactMap({ (subSchema: SubSchema) -> ObjectSchema? in
                  guard case .objectSchema(let subSchema) = subSchema, subSchema.name == "Data" else { return nil }
                  return subSchema
              }).first,
              let appClipAdvancedExperienceUpdateRequestDataAttributesSchema: ObjectSchema = appClipAdvancedExperienceUpdateRequestDataSchema.subSchemas.compactMap({ (subSchema: SubSchema) -> ObjectSchema? in
                  guard case .objectSchema(let subSchema) = subSchema, subSchema.name == "Attributes" else { return nil }
                  return subSchema
              }).first,
              let businessCategoryProperty = appClipAdvancedExperienceUpdateRequestDataAttributesSchema.properties["businessCategory"],
              let placeProperty = appClipAdvancedExperienceUpdateRequestDataAttributesSchema.properties["place"] else {
            XCTFail(); return
        }

        XCTAssertTrue(businessCategoryProperty.clearable)
        XCTAssertTrue(placeProperty.clearable)
        XCTAssertEqual(
            businessCategoryProperty.type,
            .schemaRef("AppClipAdvancedExperience.Attributes.BusinessCategory")
        )
    }

    func testApplyManualPatches() throws {
        let specString = """
        {
            "paths": {
                "/v1/ciBuildActions/{id}/relationships/buildRun" : {
                    "parameters" : [ {
                        "name" : "id",
                        "in" : "path",
                        "description" : "the id of the requested resource",
                        "schema" : {
                            "type" : "string"
                        },
                        "style" : "simple",
                        "required" : true
                    } ]
                },
                "/v1/subscriptions/{id}" : {
                    "get" : {
                        "tags" : [ "Subscriptions" ],
                        "operationId" : "subscriptions_getInstance",
                        "parameters" : [ {
                            "name" : "limit[winBackOffers]",
                            "in" : "query",
                            "description" : "maximum number of related winBackOffers returned (when they are included)",
                            "schema" : {
                                "type" : "integer",
                                "maximum" : 50
                            },
                            "style" : "form",
                            "required" : false
                        }, {
                            "name" : "fields[subscriptionOfferCodes]",
                            "in" : "query",
                            "description" : "the fields to include for returned resources of type subscriptionOfferCodes",
                            "schema" : {
                                "type" : "array",
                                "items" : {
                                    "type" : "string",
                                    "enum" : [ "name", "customerEligibilities", "offerEligibility", "duration", "offerMode", "numberOfPeriods", "active", "subscription", "oneTimeUseCodes", "customCodes", "prices" ]
                                }
                            },
                            "style" : "form",
                            "explode" : false,
                            "required" : false
                        } ],
                        "responses" : {
                            "404" : {
                                "description" : "Not found error",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/ErrorResponse"
                                        }
                                    }
                                }
                            },
                            "200" : {
                                "description" : "Single Subscription",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/SubscriptionResponse"
                                        }
                                    }
                                }
                            }
                        }
                    }
                },
                "/v1/appInfos/{id}" : {
                    "get" : {
                        "tags" : [ "AppInfos" ],
                        "operationId" : "appInfos_getInstance",
                        "parameters" : [ {
                            "name" : "include",
                            "in" : "query",
                            "description" : "comma-separated list of relationships to include",
                            "schema" : {
                                "type" : "array",
                                "items" : {
                                    "type" : "string",
                                    "enum" : [ "app", "ageRatingDeclaration", "appInfoLocalizations", "primaryCategory", "primarySubcategoryOne", "primarySubcategoryTwo", "secondaryCategory", "secondarySubcategoryOne", "secondarySubcategoryTwo" ]
                                }
                            },
                            "style" : "form",
                            "explode" : false,
                            "required" : false
                        }, {
                            "name" : "fields[ageRatingDeclarations]",
                            "in" : "query",
                            "description" : "the fields to include for returned resources of type ageRatingDeclarations",
                            "schema" : {
                                "type" : "array",
                                "items" : {
                                    "type" : "string",
                                    "enum" : [ "alcoholTobaccoOrDrugUseOrReferences", "contests", "developerAgeRatingInfoUrl", "gambling", "gamblingSimulated", "kidsAgeBand", "lootBox", "medicalOrTreatmentInformation", "profanityOrCrudeHumor", "sexualContentGraphicAndNudity", "sexualContentOrNudity", "horrorOrFearThemes", "matureOrSuggestiveThemes", "unrestrictedWebAccess", "violenceCartoonOrFantasy", "violenceRealisticProlongedGraphicOrSadistic", "violenceRealistic", "koreaAgeRatingOverride" ]
                                }
                            },
                            "style" : "form",
                            "explode" : false,
                            "required" : false,
                            "deprecated" : true
                        } ],
                        "responses" : {
                            "404" : {
                                "description" : "Not found error",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/ErrorResponse"
                                        }
                                    }
                                }
                            },
                            "200" : {
                                "description" : "Single AppInfo",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/AppInfoResponse"
                                        }
                                    }
                                }
                            }
                        }
                    }
                },
                "/v1/apps/{id}/customerReviews" : {
                    "get" : {
                        "tags" : [ "Apps" ],
                        "operationId" : "apps_customerReviews_getToManyRelated",
                        "parameters" : [ {
                            "name" : "include",
                            "in" : "query",
                            "description" : "comma-separated list of relationships to include",
                            "schema" : {
                                "type" : "array",
                                "items" : {
                                    "type" : "string",
                                    "enum" : [ "response" ]
                                }
                            },
                            "style" : "form",
                            "explode" : false
                        } ],
                        "responses" : {
                            "404" : {
                                "description" : "Not found error",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/ErrorResponse"
                                        }
                                    }
                                }
                            },
                            "200" : {
                                "description" : "Single AppInfo",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/AppInfoResponse"
                                        }
                                    }
                                }
                            }
                        }
                    }
                },
                "/v1/devices" : {
                    "get" : {
                        "tags" : [ "Devices" ],
                        "operationId" : "devices_getCollection",
                        "parameters" : [ {
                            "name" : "limit",
                            "in" : "query",
                            "description" : "maximum resources per page",
                            "schema" : {
                                "type" : "integer",
                                "maximum" : 200
                            },
                            "style" : "form"
                        }, {
                            "name" : "filter[platform]",
                            "in" : "query",
                            "description" : "filter by attribute 'platform'",
                            "schema" : {
                                "type" : "array",
                                "items" : {
                                    "type" : "string",
                                    "enum" : [ "IOS", "MAC_OS", "UNIVERSAL" ]
                                }
                            },
                            "style" : "form",
                            "explode" : false
                        } ],
                        "responses" : {
                            "404" : {
                                "description" : "Not found error",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/ErrorResponse"
                                        }
                                    }
                                }
                            },
                            "200" : {
                                "description" : "Single AppInfo",
                                "content" : {
                                    "application/json" : {
                                        "schema" : {
                                            "$ref" : "#/components/schemas/AppInfoResponse"
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            },
            "components": {
                "schemas": {
                    "BuildBundle" : {
                        "type" : "object",
                        "title" : "BuildBundle",
                        "properties" : {
                            "type" : {
                                "type" : "string",
                                "enum" : [ "buildBundles" ]
                            },
                            "id" : {
                                "type" : "string"
                            },
                            "links" : {
                                "$ref" : "#/components/schemas/ResourceLinks"
                            }
                        },
                        "required" : [ "links", "id", "type" ]
                    },
                    "BundleIdPlatform" : {
                        "type" : "string",
                        "enum" : [ "IOS", "MAC_OS", "UNIVERSAL" ]
                    },
                    "Device" : {
                        "type" : "object",
                        "title" : "Device",
                        "properties" : {
                            "type" : {
                                "type" : "string",
                                "enum" : [ "devices" ]
                            },
                            "id" : {
                                "type" : "string"
                            },
                            "attributes" : {
                                "type" : "object",
                                "properties" : {
                                    "status" : {
                                        "type" : "string",
                                        "enum" : [ "ENABLED", "DISABLED" ]
                                    },
                                    "deviceClass" : {
                                        "type" : "string",
                                        "enum" : [ "APPLE_WATCH", "IPAD", "IPHONE", "IPOD", "APPLE_TV", "MAC" ]
                                    },
                                }
                            },
                            "links" : {
                                "$ref" : "#/components/schemas/ResourceLinks"
                            }
                        },
                        "required" : [ "id", "type" ]
                    },
                    "ErrorResponse" : {
                        "type" : "object",
                        "properties" : {
                            "errors" : {
                                "type" : "array",
                                "items" : {
                                    "type" : "object",
                                    "properties" : {
                                        "id" : {
                                            "type" : "string"
                                        },
                                        "status" : {
                                            "type" : "string"
                                        },
                                        "code" : {
                                            "type" : "string"
                                        },
                                        "title" : {
                                            "type" : "string"
                                        },
                                        "detail" : {
                                            "type" : "string"
                                        },
                                        "source" : {
                                            "oneOf" : [ {
                                                "$ref" : "#/components/schemas/ErrorSourcePointer"
                                            }, {
                                                "$ref" : "#/components/schemas/ErrorSourceParameter"
                                            } ]
                                        },
                                        "meta" : {
                                            "type" : "object",
                                            "additionalProperties" : { }
                                        }
                                    },
                                    "required" : [ "code", "detail", "status", "title" ]
                                }
                            }
                        }
                    },
                    "ErrorLinks" : {
                        "type" : "object",
                        "properties" : {
                            "about" : {
                                "type" : "string",
                                "format" : "uri-reference"
                            },
                            "associated" : {
                                "type" : "string",
                                "format" : "uri-reference"
                            }
                        }
                    },
                    "AgeRatingDeclarationUpdateRequest" : {
                        "type" : "object",
                        "title" : "AgeRatingDeclarationUpdateRequest",
                        "properties" : {
                            "data" : {
                                "type" : "object",
                                "properties" : {
                                    "type" : {
                                        "type" : "string",
                                        "enum" : [ "ageRatingDeclarations" ]
                                    },
                                    "id" : {
                                        "type" : "string"
                                    },
                                    "attributes" : {
                                        "type" : "object",
                                        "properties" : {
                                            "alcoholTobaccoOrDrugUseOrReferences" : {
                                                "type" : "string",
                                                "enum" : [ "NONE", "INFREQUENT_OR_MILD", "FREQUENT_OR_INTENSE" ]
                                            },
                                            "developerAgeRatingInfoUrl": {
                                                "type": "string",
                                                "format": "uri",
                                                "nullable": true
                                            },
                                            "kidsAgeBand" : {
                                                "$ref" : "#/components/schemas/KidsAgeBand"
                                            }
                                        }
                                    }
                                },
                                "required" : [ "id", "type" ]
                            }
                        },
                        "required" : [ "data" ]
                    },
                    "AppClipAdvancedExperienceUpdateRequest" : {
                        "type" : "object",
                        "title" : "AppClipAdvancedExperienceUpdateRequest",
                        "properties" : {
                            "data" : {
                                "type" : "object",
                                "properties" : {
                                    "type" : {
                                        "type" : "string",
                                        "enum" : [ "appClipAdvancedExperiences" ]
                                    },
                                    "id" : {
                                        "type" : "string"
                                    },
                                    "attributes" : {
                                        "type" : "object",
                                        "properties" : {
                                            "businessCategory" : {
                                                "type" : "string",
                                                "enum" : [ "AUTOMOTIVE", "FINANCE" ]
                                            },
                                            "place" : {
                                                "type" : "object",
                                                "properties" : {
                                                    "names" : {
                                                        "type" : "array",
                                                        "items" : {
                                                            "type" : "string"
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                },
                                "required" : [ "id", "type" ]
                            }
                        },
                        "required" : [ "data" ]
                    },
                    "AppEvent" : {
                        "type" : "object",
                        "title" : "AppEvent",
                        "properties" : {
                            "type" : {
                                "type" : "string",
                                "enum" : [ "appEvents" ]
                            },
                            "id" : {
                                "type" : "string"
                            },
                            "attributes" : {
                                "type" : "object",
                                "properties" : {
                                    "purchaseRequirement" : {
                                        "type" : "string"
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        """
        let jsonDecoder = JSONDecoder()
        var spec = try jsonDecoder.decode(Spec.self, from: specString.data(using: .utf8)!)
        try spec.applyManualPatches()
        XCTAssertEqual(spec.paths.count, 4)

        guard case .enum(let bundleIdPlatformSchema) = spec.components.schemas["BundleIdPlatform"] else {
            XCTFail(); return
        }
        let bundleIdPlatformCaseValues = bundleIdPlatformSchema.cases.map(\.value)
        XCTAssertEqual(bundleIdPlatformCaseValues.count, 4)
        XCTAssertTrue(bundleIdPlatformCaseValues.contains("SERVICES"))

        guard case .object(let deviceSchema) = spec.components.schemas["Device"],
              let deviceAttributesSchema: ObjectSchema = deviceSchema.subSchemas.compactMap({ (subSchema: SubSchema) -> ObjectSchema? in
                  guard case .objectSchema(let subSchema) = subSchema,
                        subSchema.name == "Attributes" else {
                      return nil
                  }
                  return subSchema
              }).first,
              let statusProperty = deviceAttributesSchema.properties["status"],
              case .enumSchema(let deviceStatusSchema) = statusProperty.type else {
            XCTFail(); return
        }
        let deviceStatusCaseValues = deviceStatusSchema.cases.map(\.value)
        XCTAssertEqual(deviceStatusCaseValues.count, 3)
        XCTAssertTrue(deviceStatusCaseValues.contains("PROCESSING"))

        guard case .object(let errorResponse) = spec.components.schemas["ErrorResponse"],
              case .arrayOfSubSchema(let errorSchema) = errorResponse.properties["errors"]?.type,
              case .oneOf(_, let oneOfSchema) = errorSchema.properties["source"]?.type
        else {
            XCTFail(); return
        }
        XCTAssertFalse(errorSchema.requiredProperties.contains("detail"))
        XCTAssertEqual(oneOfSchema.options, [.schemaRef("JsonPointer"), .schemaRef("Parameter")])

        guard case .schema(let metaSchemaProperty) = errorSchema.properties["meta"]?.type,
              case .dictionary(let errorsArrayProperty) = metaSchemaProperty.properties["associatedErrors"]?.type,
              case .arrayOfSchemaRef(let errorSchemaRef) = errorsArrayProperty
        else {
            XCTFail(); return
        }
        XCTAssertEqual(errorSchemaRef, "Errors")
        XCTAssertTrue(spec.patchedSchemasWithLocation.contains {
            $0.location == .nestedProperty(rootSchemaName: "ErrorResponse", propertyPath: ["errors"])
        })
        guard case .object(let errorLinksSchema) = spec.components.schemas["ErrorLinks"],
              let seeProperty = errorLinksSchema.properties["see"],
              case .simple(let seeType) = seeProperty.type else {
            XCTFail(); return
        }
        XCTAssertEqual(seeType, .string())
        XCTAssertTrue(spec.patchedSchemasWithLocation.contains {
            $0.location == .topLevel(schemaName: "ErrorLinks")
        })
        guard let resolvedErrorsSchema = spec.resolveSchema(
            at: .nestedProperty(rootSchemaName: "ErrorResponse", propertyPath: ["errors"])
        ),
            case .object(let resolvedErrorsObjectSchema) = resolvedErrorsSchema else {
            XCTFail(); return
        }
        XCTAssertEqual(resolvedErrorsObjectSchema.name, "Errors")

        guard case .object(let ageRatingDeclarationUpdateRequestSchema) = spec.components.schemas["AgeRatingDeclarationUpdateRequest"],
              let ageRatingDeclarationUpdateRequestDataSchema: ObjectSchema = ageRatingDeclarationUpdateRequestSchema.subSchemas.compactMap({ (subSchema: SubSchema) -> ObjectSchema? in
                  guard case .objectSchema(let subSchema) = subSchema, subSchema.name == "Data" else { return nil }
                  return subSchema
              }).first,
              let ageRatingDeclarationUpdateRequestDataAttributesSchema: ObjectSchema = ageRatingDeclarationUpdateRequestDataSchema.subSchemas.compactMap({ (subSchema: SubSchema) -> ObjectSchema? in
                  guard case .objectSchema(let subSchema) = subSchema, subSchema.name == "Attributes" else { return nil }
                  return subSchema
              }).first,
              let kidsAgeBandProperty = ageRatingDeclarationUpdateRequestDataAttributesSchema.properties["kidsAgeBand"],
              let developerAgeRatingInfoUrlProperty = ageRatingDeclarationUpdateRequestDataAttributesSchema.properties["developerAgeRatingInfoUrl"] else {
            XCTFail(); return
        }
        XCTAssertTrue(kidsAgeBandProperty.clearable)
        XCTAssertTrue(developerAgeRatingInfoUrlProperty.clearable)

        guard case .object(let appClipAdvancedExperienceUpdateRequestSchema) = spec.components.schemas["AppClipAdvancedExperienceUpdateRequest"],
              let appClipAdvancedExperienceUpdateRequestDataSchema: ObjectSchema = appClipAdvancedExperienceUpdateRequestSchema.subSchemas.compactMap({ (subSchema: SubSchema) -> ObjectSchema? in
                  guard case .objectSchema(let subSchema) = subSchema, subSchema.name == "Data" else { return nil }
                  return subSchema
              }).first,
              let appClipAdvancedExperienceUpdateRequestDataAttributesSchema: ObjectSchema = appClipAdvancedExperienceUpdateRequestDataSchema.subSchemas.compactMap({ (subSchema: SubSchema) -> ObjectSchema? in
                  guard case .objectSchema(let subSchema) = subSchema, subSchema.name == "Attributes" else { return nil }
                  return subSchema
              }).first,
              let businessCategoryProperty = appClipAdvancedExperienceUpdateRequestDataAttributesSchema.properties["businessCategory"],
              let placeProperty = appClipAdvancedExperienceUpdateRequestDataAttributesSchema.properties["place"] else {
            XCTFail(); return
        }
        XCTAssertTrue(businessCategoryProperty.clearable)
        XCTAssertTrue(placeProperty.clearable)

        guard case .object(let appEventSchema) = spec.components.schemas["AppEvent"],
              case .schema(let appEventAttributesSchema) = appEventSchema.properties["attributes"]?.type,
              let purchaseRequirementProperty = appEventAttributesSchema.properties["purchaseRequirement"],
              case .enumSchema(let purchaseRequirementEnumSchema) = purchaseRequirementProperty.type
        else {
            XCTFail(); return
        }
        XCTAssertTrue(purchaseRequirementEnumSchema.cases.count == 2)
        XCTAssertEqual(purchaseRequirementEnumSchema.cases.sorted(by: { $0.value < $1.value }),
                       [EnumCase(id: "inAppPurchase", value: "IN_APP_PURCHASE"),
                        EnumCase(id: "noCostAssociated", value: "NO_COST_ASSOCIATED")])
    }

    func testApplyManualPatches_Error() throws {
        let specString = """
        {
            "paths": {},
            "components": {
                "schemas": {
                    "ErrorResponse" : {
                        "type" : "object",
                        "properties" : {
                            "errors" : {
                                "type" : "array",
                                "items" : {
                                    "type" : "object",
                                    "properties" : {
                                        "id" : {
                                            "type" : "string"
                                        },
                                        "status" : {
                                            "type" : "string"
                                        },
                                        "code" : {
                                            "type" : "string"
                                        },
                                        "title" : {
                                            "type" : "string"
                                        },
                                        "detail" : {
                                            "type" : "string"
                                        },
                                        "source" : {
                                            "oneOf" : [ {
                                                "$ref" : "#/components/schemas/ErrorSourcePointer"
                                            }, {
                                                "$ref" : "#/components/schemas/ErrorSourceBonanza"
                                            } ]
                                        }
                                    },
                                    "required" : [ "code", "detail", "title", "status" ]
                                }
                            }
                        }
                    }
                }
            }
        }
        """
        let jsonDecoder = JSONDecoder()
        var spec = try jsonDecoder.decode(Spec.self, from: specString.data(using: .utf8)!)
        XCTAssertThrowsError(try spec.applyManualPatches()) { error in
            XCTAssertEqual(error as! SpecError, .unexpectedErrorResponseSource(spec.components.schemas["ErrorResponse"]))
        }
    }

    func testPatchedSchemaDisplayNameAndRootSchemaName() {
        let topLevelLocation = Spec.Location.topLevel(schemaName: "User")
        let nestedLocation = Spec.Location.nestedProperty(rootSchemaName: "ErrorResponse", propertyPath: ["errors", "meta"])
        let patchedSchema = Spec.PatchedSchema(schema: .enum(.init(name: "Status", type: "String", caseValues: ["READY"])), location: nestedLocation)

        XCTAssertEqual(topLevelLocation.rootSchemaName, "User")
        XCTAssertEqual(nestedLocation.rootSchemaName, "ErrorResponse")
        XCTAssertEqual(patchedSchema.displayName, "ErrorResponse.errors.meta")
        XCTAssertEqual(Spec.PatchedSchema(schema: .enum(.init(name: "User", type: "String", caseValues: ["READY"])), location: topLevelLocation).displayName, "User")
    }

    func testResolveSchemaVariants() throws {
        let itemSchema = ObjectSchema(name: "Item", url: "", properties: ["id": .init(type: .simple(.string()))])
        let enumSchema = EnumSchema(name: "State", type: "String", caseValues: ["READY"])
        let rootSchema = ObjectSchema(
            name: "Root",
            url: "",
            properties: [
                "nested": .init(type: .schema(.init(name: "Nested", url: "", properties: ["value": .init(type: .simple(.string()))]))),
                "items": .init(type: .arrayOfSubSchema(itemSchema)),
                "state": .init(type: .enumSchema(enumSchema)),
                "states": .init(type: .arrayOfEnumSchema(enumSchema)),
                "reference": .init(type: .schemaRef("Referenced")),
                "references": .init(type: .arrayOfSchemaRef("Referenced"))
            ]
        )
        let referencedSchema = ObjectSchema(name: "Referenced", url: "", properties: ["name": .init(type: .simple(.string()))])
        let spec = try Spec(paths: [:], components: .init(schemas: [
            "Root": .object(rootSchema),
            "Referenced": .object(referencedSchema)
        ]))

        XCTAssertEqual(spec.resolveSchema(at: .topLevel(schemaName: "Root")), .object(rootSchema))
        XCTAssertEqual(spec.resolveSchema(at: .nestedProperty(rootSchemaName: "Root", propertyPath: ["nested"])), .object(.init(name: "Nested", url: "", properties: ["value": .init(type: .simple(.string()))])))
        XCTAssertEqual(spec.resolveSchema(at: .nestedProperty(rootSchemaName: "Root", propertyPath: ["items"])), .object(itemSchema))
        XCTAssertEqual(spec.resolveSchema(at: .nestedProperty(rootSchemaName: "Root", propertyPath: ["state"])), .enum(enumSchema))
        XCTAssertEqual(spec.resolveSchema(at: .nestedProperty(rootSchemaName: "Root", propertyPath: ["states"])), .enum(enumSchema))
        XCTAssertEqual(spec.resolveSchema(at: .nestedProperty(rootSchemaName: "Root", propertyPath: ["reference"])), .object(referencedSchema))
        XCTAssertEqual(spec.resolveSchema(at: .nestedProperty(rootSchemaName: "Root", propertyPath: ["references"])), .object(referencedSchema))
        XCTAssertNil(spec.resolveSchema(at: .nestedProperty(rootSchemaName: "Root", propertyPath: ["missing"])))
    }
}
