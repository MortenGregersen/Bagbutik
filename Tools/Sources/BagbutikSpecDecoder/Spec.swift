import BagbutikStringExtensions
import Foundation

/// The decoded App Store Connect OpenAPI specification used by the generator pipeline.
public struct Spec: Decodable {
    /// The paths contained in the spec
    public var paths: [String: Path]
    /// The components contained in the spec
    public var components: Components
    private var patchedSchemaEntries = [PatchedSchema]()
    /// The schemas patched manually
    public var patchedSchemas: [Schema] { patchedSchemaEntries.map(\.schema) }
    /// The schemas patched manually, with location information in the spec
    public var patchedSchemasWithLocation: [PatchedSchema] { patchedSchemaEntries }

    public struct PatchedSchema: Equatable, Sendable {
        public let schema: Schema
        public let location: Location

        public init(schema: Schema, location: Location) {
            self.schema = schema
            self.location = location
        }

        public var displayName: String {
            switch location {
            case .topLevel(let schemaName):
                return schemaName
            case .nestedProperty(let rootSchemaName, let propertyPath):
                guard !propertyPath.isEmpty else { return rootSchemaName }
                return "\(rootSchemaName).\(propertyPath.joined(separator: "."))"
            }
        }
    }

    public enum Location: Equatable, Sendable {
        case topLevel(schemaName: String)
        case nestedProperty(rootSchemaName: String, propertyPath: [String])

        public var rootSchemaName: String {
            switch self {
            case .topLevel(let schemaName):
                return schemaName
            case .nestedProperty(let rootSchemaName, _):
                return rootSchemaName
            }
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        paths = try container.decode([String: Path].self, forKey: .paths)
        components = try container.decode(Components.self, forKey: .components)
    }

    init(paths: [String: Path], components: Components) throws {
        self.paths = paths
        self.components = components
    }

    /**
     Reuses equivalent schemas instead of keeping duplicated nested definitions.

     This reduces churn in generated code and makes related request and response types refer to
     the same enum definitions where Apple's spec describes the same concept more than once.
     */
    public mutating func flattenIdenticalSchemas() {
        for (pathKey, path) in paths {
            var path = path
            for operation in path.operations {
                let operationIndex = path.operations.firstIndex(of: operation)!
                var operation = operation
                operation.parameters?
                    .forEach { parameter in
                        guard let parameterIndex = operation.parameters?.firstIndex(of: parameter),
                              case .filter(let parameterName, let parameterValueType, let parameterRequired, let parameterDocumentation) = parameter,
                              case .enum(let type, let values) = parameterValueType else { return }
                        let parameterEnumSchema = EnumSchema(name: parameterName.capitalizingFirstLetter(), type: type.lowercased(), caseValues: values)
                        var newType: String?
                        let mainTypeComponents = path.info.mainType.splitCamelCase()
                        let potentialEnumSchemas = components.schemas.compactMap { _, schema in
                            if case .enum(let enumSchema) = schema, enumSchema.cases.map(\.value) == parameterEnumSchema.cases.map(\.value) {
                                return enumSchema
                            }
                            return nil
                        }.sorted(by: { lhs, rhs in
                            let lhsComponents = lhs.name.splitCamelCase()
                            let lhsScore = zip(lhsComponents, mainTypeComponents)
                                .filter { $0 == $1 }
                                .count
                            let rhsComponents = rhs.name.splitCamelCase()
                            let rhsScore = zip(rhsComponents, mainTypeComponents)
                                .filter { $0 == $1 }
                                .count
                            return lhsScore > rhsScore
                        })
                        if let enumSchema: EnumSchema = potentialEnumSchemas.first {
                            newType = enumSchema.name
                            var enumSchema = enumSchema
                            enumSchema.additionalProtocols.insert("ParameterValue")
                            components.schemas[enumSchema.name] = .enum(enumSchema)
                        } else if case .object(var mainSchema) = components.schemas[path.info.mainType],
                                  case .objectSchema(var mainAttributesSchema) = mainSchema.subSchemas.first(where: { $0.name == "Attributes" }),
                                  let propertyInfo = mainAttributesSchema.properties.compactMap({ (propertyName: String, mainAttributesProperty: Property) -> (name: String, schema: EnumSchema)? in
                                      guard case .enumSchema(let mainAttributesPropertySchema) = mainAttributesProperty.type,
                                            mainAttributesPropertySchema.cases == parameterEnumSchema.cases else { return nil }
                                      return (name: propertyName, schema: mainAttributesPropertySchema)
                                  }).first {
                            newType = "\(path.info.mainType).Attributes.\(propertyInfo.name.capitalizingFirstLetter())"
                            var enumSchema = propertyInfo.schema
                            enumSchema.additionalProtocols.insert("ParameterValue")
                            mainAttributesSchema.properties[propertyInfo.name]?.type = .enumSchema(enumSchema)
                            mainSchema.properties["attributes"]?.type = .schema(mainAttributesSchema)
                            components.schemas[path.info.mainType] = .object(mainSchema)
                        }
                        if let newType {
                            operation.parameters?[parameterIndex] = .filter(name: parameterName, type: .simple(type: .init(type: newType)), required: parameterRequired, documentation: parameterDocumentation)
                        }
                    }
                path.operations[operationIndex] = operation
            }
            paths[pathKey] = path
        }
        for suffix in ["CreateRequest", "UpdateRequest"] {
            components.schemas
                .filter { $0.key.hasSuffix(suffix) }
                .forEach { (targetSchemaName: String, targetSchema: Schema) in
                    // targetSchema: The schema to change, to use a schema ref instead of duplicate sub schema
                    // mainSchema: The schema containing the only sub schema, which the targetSchema should refer to
                    guard case .object(var targetSchema) = targetSchema else { return }
                    let mainSchemaName = String(targetSchemaName.dropLast(suffix.lengthOfBytes(using: .utf8)))
                    guard case .object(let mainSchema) = components.schemas[mainSchemaName],
                          let targetDataProperty = targetSchema.properties["data"],
                          case .schema(var targetDataSchema) = targetDataProperty.type,
                          case .schema(var targetDataAttributesSchema) = targetDataSchema.properties["attributes"]?.type
                    else { return }
                    for (targetDataAttributesPropertyName, targetDataAttributesProperty) in targetDataAttributesSchema.properties {
                        guard case .enumSchema(let targetDataAttributesPropertySchema) = targetDataAttributesProperty.type,
                              case .objectSchema(let mainAttributesSchema) = mainSchema.subSchemas.filter({ $0.name == "Attributes" }).first,
                              mainAttributesSchema.properties.contains(where: { (_: String, mainAttributesProperty: Property) in
                                  guard case .enumSchema(let mainAttributesPropertySchema) = mainAttributesProperty.type else { return false }
                                  return mainAttributesPropertySchema.name == targetDataAttributesPropertySchema.name
                                      && mainAttributesPropertySchema.cases == targetDataAttributesPropertySchema.cases
                              }) else { continue }
                        targetDataAttributesSchema.properties[targetDataAttributesPropertyName] = .init(
                            type: .schemaRef("\(mainSchemaName).Attributes.\(targetDataAttributesPropertySchema.name)"),
                            deprecated: targetDataAttributesProperty.deprecated,
                            clearable: targetDataAttributesProperty.clearable
                        )
                    }
                    targetDataSchema.properties["attributes"]?.type = .schema(targetDataAttributesSchema)
                    targetSchema.properties["data"] = .init(type: .schema(targetDataSchema), deprecated: targetDataProperty.deprecated)
                    components.schemas[targetSchemaName] = .object(targetSchema)
                }
        }
    }

    /**
     Applies Bagbutik's manual corrections for known issues in Apple's published spec.

     These patches cover mismatches that would otherwise produce incorrect generated models or
     leave important runtime values undocumented.
     */
    public mutating func applyManualPatches() throws {
        patchedSchemaEntries.removeAll()

        // Remove all paths with no operations
        paths = paths.filter { !$0.value.operations.isEmpty }

        // The API returns arrays for these fields, which the spec describes as single values.
        // Keep accepting single values for callers decoding previously encoded models.
        if case .object(var insight) = components.schemas["MetricsInsight"],
           insight.properties["referenceVersions"] != nil {
            insight.properties["referenceVersions"]?.type = .arrayOfSimple(.string())
            insight.properties["referenceVersions"]?.acceptsSingleArrayElement = true
            components.schemas["MetricsInsight"] = .object(insight)
            addPatchedSchema(.object(insight), location: .topLevel(schemaName: "MetricsInsight"))
        }
        patchPercentageBreakdown(in: "xcodeMetrics", pointPath: ["productData", "metricCategories", "metrics", "datasets", "points"])
        patchPercentageBreakdown(in: "xcodeOverview", pointPath: ["categories", "sections", "datasets", "points"])

        // FB25354273: The live API rejects `limit` for this relationship with PARAMETER_ERROR.ILLEGAL.
        // Observed October 28, 2026, although Apple's spec declares the parameter.
        let capabilitiesPath = "/v1/bundleIds/{id}/bundleIdCapabilities"
        if var path = paths[capabilitiesPath],
           let operationIndex = path.operations.firstIndex(where: { $0.method == .get }) {
            path.operations[operationIndex].parameters?.removeAll {
                if case .limit(name: "limit", documentation: _, maximum: _) = $0 {
                    return true
                }
                return false
            }
            paths[capabilitiesPath] = path
        }

        // Add the case `SERVICES` to BundleIdPlatform
        // Apple's OpenAPI spec doesn't include Service IDs (like "Sign in with Apple"). Reported to Apple 14/10/22 as a later comment on FB8977648.
        if case .enum(var bundleIdPlatformSchema) = components.schemas["BundleIdPlatform"] {
            if !bundleIdPlatformSchema.cases.contains(where: { $0.value == "SERVICES" }) {
                bundleIdPlatformSchema.cases.append(EnumCase(id: "services", value: "SERVICES", documentation: "A string that represents a service."))
            }
            components.schemas["BundleIdPlatform"] = .enum(bundleIdPlatformSchema)
            addPatchedSchema(.enum(bundleIdPlatformSchema), location: .topLevel(schemaName: "BundleIdPlatform"))
        }
        let pathsMissingServicesPlatformParameter = ["/v1/bundleIds", "/v1/devices"]
        for path in pathsMissingServicesPlatformParameter {
            if var getPath = paths[path],
               let operationIndex = getPath.operations.firstIndex(where: { $0.method == .get }),
               let parameterIndex = getPath.operations[operationIndex].parameters?.firstIndex(where: {
                   if case .filter(let name, _, _, _) = $0 {
                       name == "platform"
                   } else {
                       false
                   }
               }),
               case .filter(let name, let type, let required, let documentation) = getPath.operations[operationIndex].parameters?[parameterIndex],
               case .enum(let valueType, var values) = type {
                var operation = getPath.operations[operationIndex]
                values.append("SERVICES")
                operation.parameters?[parameterIndex] = .filter(
                    name: name,
                    type: .enum(type: valueType, values: values),
                    required: required,
                    documentation: documentation
                )
                getPath.operations[operationIndex] = operation
                paths[path] = getPath
            }
        }

        if case .object(var deviceSchema) = components.schemas["Device"],
           var deviceAttributesSchema: ObjectSchema = deviceSchema.subSchemas.compactMap({ (subSchema: SubSchema) -> ObjectSchema? in
               guard case .objectSchema(let subSchema) = subSchema,
                     subSchema.name == "Attributes" else {
                   return nil
               }
               return subSchema
           }).first {
            // Add the case `PROCESSING` to Device.Status
            // Apple's OpenAPI spec doesn't include Processing as status for Device.
            if var statusProperty = deviceAttributesSchema.properties["status"],
               case .enumSchema(var statusEnum) = statusProperty.type {
                var values = statusEnum.cases
                values.append(EnumCase(id: "processing", value: "PROCESSING"))
                statusEnum.cases = values
                statusProperty.type = PropertyType.enumSchema(statusEnum)
                deviceAttributesSchema.properties["status"] = statusProperty
                deviceSchema.properties["attributes"]?.type = .schema(deviceAttributesSchema)
                components.schemas["Device"] = .object(deviceSchema)
            }
        }

        // FB25217452: The live API returns ACTIVE and INACTIVE, but spec 4.5.1 omits them.
        // FB25371939: PENDING is also returned immediately after successful placement creation.
        let placementStates = [EnumCase(id: "active", value: "ACTIVE"), EnumCase(id: "inactive", value: "INACTIVE"), EnumCase(id: "pending", value: "PENDING")]
        if case .enum(var placementStateSchema) = components.schemas["AppAssetLibraryPlacementState"] {
            for state in placementStates where !placementStateSchema.cases.contains(where: { $0.value == state.value }) {
                placementStateSchema.cases.append(state)
            }
            components.schemas["AppAssetLibraryPlacementState"] = .enum(placementStateSchema)
            addPatchedSchema(.enum(placementStateSchema), location: .topLevel(schemaName: "AppAssetLibraryPlacementState"))

            // Keep placement state filters aligned so flattening reuses the patched enum.
            for pathKey in paths.keys.sorted() where pathKey.hasSuffix("/placements") {
                guard var path = paths[pathKey],
                      let operationIndex = path.operations.firstIndex(where: { $0.method == .get }),
                      let parameterIndex = path.operations[operationIndex].parameters?.firstIndex(where: {
                          if case .filter(let name, _, _, _) = $0 { name == "state" } else { false }
                      }),
                      case .filter(let name, let type, let required, let documentation) = path.operations[operationIndex].parameters?[parameterIndex],
                      case .enum(let valueType, var values) = type else { continue }
                for state in placementStates where !values.contains(state.value) {
                    values.append(state.value)
                }
                path.operations[operationIndex].parameters?[parameterIndex] = .filter(
                    name: name, type: .enum(type: valueType, values: values), required: required, documentation: documentation)
                paths[pathKey] = path
            }
        }

        // FB25217789: mediaType belongs to attributes, not relationships.
        // Both relationship keys can appear in a response, with the unused linkage null.
        if case .object(var placementSchema) = components.schemas["AppAssetLibraryPlacement"],
           case .oneOf(_, let relationships)? = placementSchema.properties["relationships"]?.type,
           relationships.discriminator?.propertyName == "mediaType",
           case .object(let imageRelationships) = components.schemas["AppAssetLibraryPlacementImageRelationships"],
           case .object(let videoRelationships) = components.schemas["AppAssetLibraryPlacementVideoRelationships"] {
            let schema = ObjectSchema(
                name: "Relationships",
                url: placementSchema.url + "/relationships",
                properties: imageRelationships.properties.merging(videoRelationships.properties) { first, _ in first },
                requiredProperties: Array(Set(imageRelationships.requiredProperties).intersection(videoRelationships.requiredProperties)).sorted())
            placementSchema.properties["relationships"]?.type = .schema(schema)
            components.schemas["AppAssetLibraryPlacement"] = .object(placementSchema)
            addPatchedSchema(.object(placementSchema), location: .topLevel(schemaName: "AppAssetLibraryPlacement"))
        }

        // FB22529824: Add `see` to ErrorLinks
        // Some App Store Connect errors include a `links.see` URL for resolving the issue,
        // but Apple's OpenAPI spec currently omits that property from ErrorLinks.
        if case .object(var errorLinksSchema) = components.schemas["ErrorLinks"],
           errorLinksSchema.properties["see"] == nil {
            errorLinksSchema.properties["see"] = .init(type: .simple(.string()))
            components.schemas["ErrorLinks"] = .object(errorLinksSchema)
            addPatchedSchema(.object(errorLinksSchema), location: .topLevel(schemaName: "ErrorLinks"))
        }

        // Fix up the names of the sub schemas of ErrorResponse.Errors
        if components.schemas["ErrorResponse"] != nil {
            guard case .object(var errorResponseSchema) = components.schemas["ErrorResponse"],
                  let errorsProperty = errorResponseSchema.properties["errors"],
                  case .arrayOfSubSchema(var errorSchema) = errorsProperty.type,
                  var sourceProperty = errorSchema.properties["source"],
                  case .oneOf(let sourcePropertyName, var sourceOneOfSchema) = sourceProperty.type,
                  let pointerIndex = sourceOneOfSchema.options.firstIndex(of: .schemaRef("ErrorSourcePointer")),
                  let parameterIndex = sourceOneOfSchema.options.firstIndex(of: .schemaRef("ErrorSourceParameter"))
            else {
                throw SpecError.unexpectedErrorResponseSource(components.schemas["ErrorResponse"])
            }
            sourceOneOfSchema.options[pointerIndex] = .schemaRef("JsonPointer")
            sourceOneOfSchema.options[parameterIndex] = .schemaRef("Parameter")
            sourceProperty.type = .oneOf(name: sourcePropertyName, schema: sourceOneOfSchema)
            errorSchema.properties["source"] = sourceProperty

            // FB12292035: Mark `detail` as optional on ErrorResponse.Errors
            // In Apple's OpenAPI spec the `detail` property on `ErrorResponse.Errors` is marked as `required`.
            // On 12/1/23 some errors (with status code 409) has been observed, with no `detail`.
            errorSchema.requiredProperties.removeAll(where: { $0 == "detail" })
            addPatchedSchema(.object(errorSchema), location: .nestedProperty(rootSchemaName: "ErrorResponse", propertyPath: ["errors"]))

            // FB12292035: Add `associatedErrors` to the `meta` property on ErrorResponse.Errors
            // In Apple's OpenAPI spec and documentation the `meta` property does not include the `associatedErrors` (last checked 26/1/24).
            // But it is observed when creating a ReviewSubmissionItem with an AppStoreVersion fails.
            if let metaProperty = errorSchema.properties["meta"],
               case .dictionary = metaProperty.type {
                errorSchema.properties["meta"] = Property(type: .schema(.init(
                    name: "Meta",
                    url: "",
                    properties: [
                        "associatedErrors": .init(type: .dictionary(.arrayOfSchemaRef("Errors"))),
                        "additionalProperties": metaProperty
                    ]
                )))
            }
            errorResponseSchema.additionalProtocols.insert("Error")
            errorResponseSchema.properties["errors"]?.type = .arrayOfSubSchema(errorSchema)
            components.schemas["ErrorResponse"] = .object(errorResponseSchema)
            addPatchedSchema(.object(errorResponseSchema), location: .topLevel(schemaName: "ErrorResponse"))
        }

        // Marks the `kidsAgeBand` and `developerAgeRatingInfoUrl` properties on `AgeRatingDeclarationUpdateRequest.Data.Attributes` as clearable.
        // Apple's OpenAPI spec has no information about how to clear a value in an update request.
        // To tell Apple to clear a value, it has to be `null`, but properties with `null` values normally get omitted.
        // If the `developerAgeRatingInfoUrl` is set to empty string it complains about the format.
        if case .object(var ageRatingDeclarationUpdateRequestSchema) = components.schemas["AgeRatingDeclarationUpdateRequest"] {
            if var ageRatingDeclarationUpdateRequestDataSchema: ObjectSchema = ageRatingDeclarationUpdateRequestSchema.subSchemas.compactMap({ (subSchema: SubSchema) -> ObjectSchema? in
                guard case .objectSchema(let subSchema) = subSchema, subSchema.name == "Data" else { return nil }
                return subSchema
            }).first,
                var ageRatingDeclarationUpdateRequestDataAttributesSchema: ObjectSchema = ageRatingDeclarationUpdateRequestDataSchema.subSchemas.compactMap({ (subSchema: SubSchema) -> ObjectSchema? in
                    guard case .objectSchema(let subSchema) = subSchema, subSchema.name == "Attributes" else { return nil }
                    return subSchema
                }).first,
                let kidsAgeBandProperty = ageRatingDeclarationUpdateRequestDataAttributesSchema.properties["kidsAgeBand"],
                let developerAgeRatingInfoUrlProperty = ageRatingDeclarationUpdateRequestDataAttributesSchema.properties["developerAgeRatingInfoUrl"] {
                ageRatingDeclarationUpdateRequestDataAttributesSchema.properties["kidsAgeBand"] = .init(type: kidsAgeBandProperty.type, deprecated: kidsAgeBandProperty.deprecated, clearable: true)
                ageRatingDeclarationUpdateRequestDataAttributesSchema.properties["developerAgeRatingInfoUrl"] = .init(type: developerAgeRatingInfoUrlProperty.type, deprecated: developerAgeRatingInfoUrlProperty.deprecated, clearable: true)
                ageRatingDeclarationUpdateRequestDataSchema.properties["attributes"]?.type = .schema(ageRatingDeclarationUpdateRequestDataAttributesSchema)
                ageRatingDeclarationUpdateRequestSchema.properties["data"]?.type = .schema(ageRatingDeclarationUpdateRequestDataSchema)
                components.schemas["AgeRatingDeclarationUpdateRequest"] = .object(ageRatingDeclarationUpdateRequestSchema)
            }
            addPatchedSchema(.object(ageRatingDeclarationUpdateRequestSchema), location: .topLevel(schemaName: "AgeRatingDeclarationUpdateRequest"))
        }

        // Marks the `businessCategory` and `place` properties on `AppClipAdvancedExperienceUpdateRequest.Data.Attributes` as clearable.
        // Apple's OpenAPI spec does not express that these can be removed with `null`, but the API expects that.
        if case .object(var appClipAdvancedExperienceUpdateRequestSchema) = components.schemas["AppClipAdvancedExperienceUpdateRequest"] {
            if var appClipAdvancedExperienceUpdateRequestDataSchema: ObjectSchema = appClipAdvancedExperienceUpdateRequestSchema.subSchemas.compactMap({ (subSchema: SubSchema) -> ObjectSchema? in
                guard case .objectSchema(let subSchema) = subSchema, subSchema.name == "Data" else { return nil }
                return subSchema
            }).first,
               var appClipAdvancedExperienceUpdateRequestDataAttributesSchema: ObjectSchema = appClipAdvancedExperienceUpdateRequestDataSchema.subSchemas.compactMap({ (subSchema: SubSchema) -> ObjectSchema? in
                   guard case .objectSchema(let subSchema) = subSchema, subSchema.name == "Attributes" else { return nil }
                   return subSchema
               }).first,
               let businessCategoryProperty = appClipAdvancedExperienceUpdateRequestDataAttributesSchema.properties["businessCategory"],
               let placeProperty = appClipAdvancedExperienceUpdateRequestDataAttributesSchema.properties["place"] {
                appClipAdvancedExperienceUpdateRequestDataAttributesSchema.properties["businessCategory"] = .init(type: businessCategoryProperty.type, deprecated: businessCategoryProperty.deprecated, clearable: true)
                appClipAdvancedExperienceUpdateRequestDataAttributesSchema.properties["place"] = .init(type: placeProperty.type, deprecated: placeProperty.deprecated, clearable: true)
                appClipAdvancedExperienceUpdateRequestDataSchema.properties["attributes"]?.type = .schema(appClipAdvancedExperienceUpdateRequestDataAttributesSchema)
                appClipAdvancedExperienceUpdateRequestSchema.properties["data"]?.type = .schema(appClipAdvancedExperienceUpdateRequestDataSchema)
                components.schemas["AppClipAdvancedExperienceUpdateRequest"] = .object(appClipAdvancedExperienceUpdateRequestSchema)
            }
            addPatchedSchema(.object(appClipAdvancedExperienceUpdateRequestSchema), location: .topLevel(schemaName: "AppClipAdvancedExperienceUpdateRequest"))
        }

        // FB16908301: Adds list of `PurchaseRequirement` to `AppEvent`.
        if case .object(var appEventSchema) = components.schemas["AppEvent"] {
            if case.schema(var appEventAttributesSchema) = appEventSchema.properties["attributes"]?.type,
                var purchaseRequirementProperty = appEventAttributesSchema.properties["purchaseRequirement"],
                case .simple = purchaseRequirementProperty.type {
                let purchaseRequirementEnum = EnumSchema(name: "PurchaseRequirement", type: "String", caseValues: ["NO_COST_ASSOCIATED", "IN_APP_PURCHASE"])
                purchaseRequirementProperty.type = .enumSchema(purchaseRequirementEnum)
                appEventAttributesSchema.properties["purchaseRequirement"] = purchaseRequirementProperty
                appEventSchema.properties["attributes"]?.type = .schema(appEventAttributesSchema)
                components.schemas["AppEvent"] = .object(appEventSchema)
            }
            addPatchedSchema(.object(appEventSchema), location: .topLevel(schemaName: "AppEvent"))
        }

        // Remove "StringToStringMap" - this is replaced with a [String: String] in the generated code
        components.schemas.removeValue(forKey: "StringToStringMap")
    }

    private mutating func patchPercentageBreakdown(in schemaName: String, pointPath: [String]) {
        guard case .object(var schema) = components.schemas[schemaName],
              Self.patchPercentageBreakdown(in: &schema, pointPath: pointPath[...]) else { return }
        components.schemas[schemaName] = .object(schema)
        addPatchedSchema(.object(schema), location: .topLevel(schemaName: schemaName))
    }

    private static func patchPercentageBreakdown(in schema: inout ObjectSchema, pointPath: ArraySlice<String>) -> Bool {
        if let propertyName = pointPath.first {
            guard case .arrayOfSubSchema(var child) = schema.properties[propertyName]?.type,
                  patchPercentageBreakdown(in: &child, pointPath: pointPath.dropFirst()) else { return false }
            schema.properties[propertyName]?.type = .arrayOfSubSchema(child)
            return true
        }
        switch schema.properties["percentageBreakdown"]?.type {
        case .schema(let breakdown), .arrayOfSubSchema(let breakdown):
            schema.properties["percentageBreakdown"]?.type = .arrayOfSubSchema(breakdown)
            schema.properties["percentageBreakdown"]?.acceptsSingleArrayElement = true
            return true
        default:
            return false
        }
    }

    public func resolveSchema(at location: Location) -> Schema? {
        switch location {
        case .topLevel(let schemaName):
            return components.schemas[schemaName]
        case .nestedProperty(let rootSchemaName, let propertyPath):
            guard var currentSchema = components.schemas[rootSchemaName] else { return nil }
            for propertyName in propertyPath {
                guard case .object(let objectSchema) = currentSchema,
                      let property = objectSchema.properties[propertyName] else { return nil }
                switch property.type {
                case .schema(let objectSchema):
                    currentSchema = .object(objectSchema)
                case .arrayOfSubSchema(let objectSchema):
                    currentSchema = .object(objectSchema)
                case .enumSchema(let enumSchema):
                    currentSchema = .enum(enumSchema)
                case .arrayOfEnumSchema(let enumSchema):
                    currentSchema = .enum(enumSchema)
                case .schemaRef(let schemaName), .arrayOfSchemaRef(let schemaName):
                    guard let resolvedSchema = components.schemas[schemaName] else { return nil }
                    currentSchema = resolvedSchema
                default:
                    return nil
                }
            }
            return currentSchema
        }
    }

    private mutating func addPatchedSchema(_ schema: Schema, location: Location) {
        patchedSchemaEntries.append(.init(schema: schema, location: location))
    }

    /// A wrapper for schemas to ease decoding
    public struct Components: Decodable {
        /// A list of schema names and their representation
        public var schemas: [String: Schema]
    }

    private enum CodingKeys: String, CodingKey {
        case paths
        case components
    }
}

/// Errors that can occur when loading the spec
public enum SpecError: Error {
    /// The declaration of ErrorResponse.Source is not as expected
    case unexpectedErrorResponseSource(Schema?)
}

extension SpecError: Equatable {}
